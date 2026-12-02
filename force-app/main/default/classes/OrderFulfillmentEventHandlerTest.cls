@IsTest
private class OrderFulfillmentEventHandlerTest {
    private static FulfillmentTestDataFactory.Scenario reservedScenario(
        String region,
        Decimal quantity,
        Decimal available
    ) {
        FulfillmentTestDataFactory.Scenario scenario = FulfillmentTestDataFactory.buildScenario(
            region,
            quantity,
            available,
            'Pending'
        );
        InventoryReservationService.reserveOrder(scenario.order.Id);
        return scenario;
    }

    private static void publishEvent(Id orderId, Id warehouseId, String action, String correlationId) {
        EventBus.publish(new Order_Fulfillment_Event__e(
            Order_Id__c = String.valueOf(orderId),
            Warehouse_Id__c = warehouseId == null ? null : String.valueOf(warehouseId),
            Action__c = action,
            Correlation_Id__c = correlationId
        ));
        Test.getEventBus().deliver();
    }

    @IsTest
    static void reserveActionReservesOrder() {
        FulfillmentTestDataFactory.Scenario scenario = FulfillmentTestDataFactory.buildScenario(
            'North',
            6,
            20,
            'Pending'
        );

        Test.startTest();
        publishEvent(scenario.order.Id, scenario.warehouse.Id, 'RESERVE', 'corr-reserve');
        Test.stopTest();

        Order order = FulfillmentTestDataFactory.reloadOrder(scenario.order.Id);
        System.assertEquals('Reserved', order.Fulfillment_Status__c);
        System.assertEquals(scenario.warehouse.Id, order.Assigned_Warehouse__c);
        System.assertEquals(14, FulfillmentTestDataFactory.reloadInventory(scenario.inventory.Id).Available_Quantity__c);
    }

    @IsTest
    static void shipActionConsumesReservedStock() {
        FulfillmentTestDataFactory.Scenario scenario = reservedScenario('North', 4, 10);

        Test.startTest();
        publishEvent(scenario.order.Id, scenario.warehouse.Id, 'SHIP', 'corr-ship');
        Test.stopTest();

        Order order = FulfillmentTestDataFactory.reloadOrder(scenario.order.Id);
        System.assertEquals('Shipped', order.Fulfillment_Status__c);
        System.assertEquals(
            'Fulfilled',
            FulfillmentTestDataFactory.reloadOrderItem(scenario.orderItem.Id).Reservation_Status__c
        );

        Inventory_Item__c inventory = FulfillmentTestDataFactory.reloadInventory(scenario.inventory.Id);
        System.assertEquals(6, inventory.Available_Quantity__c);
        System.assertEquals(0, inventory.Reserved_Quantity__c);

        List<Fulfillment_Audit__c> audits = [
            SELECT Id, Event_Type__c, Details__c
            FROM Fulfillment_Audit__c
            WHERE Order__c = :scenario.order.Id AND Event_Type__c = 'Shipped'
        ];
        System.assertEquals(1, audits.size());
        System.assert(audits[0].Details__c.contains('corr-ship'));
    }

    @IsTest
    static void cancelActionReleasesReservedStock() {
        FulfillmentTestDataFactory.Scenario scenario = reservedScenario('North', 4, 10);

        Test.startTest();
        publishEvent(scenario.order.Id, scenario.warehouse.Id, 'CANCEL', 'corr-cancel');
        Test.stopTest();

        Order order = FulfillmentTestDataFactory.reloadOrder(scenario.order.Id);
        System.assertEquals('Cancelled', order.Fulfillment_Status__c);
        System.assertEquals(null, order.Assigned_Warehouse__c);
        System.assertEquals(
            'Pending',
            FulfillmentTestDataFactory.reloadOrderItem(scenario.orderItem.Id).Reservation_Status__c
        );

        Inventory_Item__c inventory = FulfillmentTestDataFactory.reloadInventory(scenario.inventory.Id);
        System.assertEquals(10, inventory.Available_Quantity__c);
        System.assertEquals(0, inventory.Reserved_Quantity__c);

        List<Fulfillment_Audit__c> audits = [
            SELECT Id, Event_Type__c, Details__c
            FROM Fulfillment_Audit__c
            WHERE Order__c = :scenario.order.Id AND Event_Type__c = 'Released'
        ];
        System.assertEquals(1, audits.size());
        System.assert(audits[0].Details__c.contains('corr-cancel'));
    }

    @IsTest
    static void cancelWinsOverShipForSameOrder() {
        FulfillmentTestDataFactory.Scenario scenario = reservedScenario('North', 3, 10);

        Test.startTest();
        EventBus.publish(new List<Order_Fulfillment_Event__e>{
            new Order_Fulfillment_Event__e(
                Order_Id__c = String.valueOf(scenario.order.Id),
                Action__c = 'SHIP',
                Correlation_Id__c = 'corr-both-ship'
            ),
            new Order_Fulfillment_Event__e(
                Order_Id__c = String.valueOf(scenario.order.Id),
                Action__c = 'CANCEL',
                Correlation_Id__c = 'corr-both-cancel'
            )
        });
        Test.getEventBus().deliver();
        Test.stopTest();

        Order order = FulfillmentTestDataFactory.reloadOrder(scenario.order.Id);
        System.assertEquals('Cancelled', order.Fulfillment_Status__c);
        Inventory_Item__c inventory = FulfillmentTestDataFactory.reloadInventory(scenario.inventory.Id);
        System.assertEquals(10, inventory.Available_Quantity__c);
        System.assertEquals(0, inventory.Reserved_Quantity__c);
    }

    @IsTest
    static void shipIsIgnoredForUnreservedOrder() {
        FulfillmentTestDataFactory.Scenario scenario = FulfillmentTestDataFactory.buildScenario(
            'North',
            5,
            20,
            'Pending'
        );

        Test.startTest();
        publishEvent(scenario.order.Id, scenario.warehouse.Id, 'SHIP', 'corr-unreserved');
        Test.stopTest();

        System.assertEquals('Pending', FulfillmentTestDataFactory.reloadOrder(scenario.order.Id).Fulfillment_Status__c);
        System.assertEquals(20, FulfillmentTestDataFactory.reloadInventory(scenario.inventory.Id).Available_Quantity__c);
        System.assertEquals(
            'Pending',
            FulfillmentTestDataFactory.reloadOrderItem(scenario.orderItem.Id).Reservation_Status__c
        );
    }

    @IsTest
    static void cancelIsIgnoredForShippedOrder() {
        FulfillmentTestDataFactory.Scenario scenario = reservedScenario('North', 2, 10);

        Test.startTest();
        publishEvent(scenario.order.Id, scenario.warehouse.Id, 'SHIP', 'corr-ship-first');
        publishEvent(scenario.order.Id, scenario.warehouse.Id, 'CANCEL', 'corr-cancel-after-ship');
        Test.stopTest();

        System.assertEquals('Shipped', FulfillmentTestDataFactory.reloadOrder(scenario.order.Id).Fulfillment_Status__c);
        Inventory_Item__c inventory = FulfillmentTestDataFactory.reloadInventory(scenario.inventory.Id);
        System.assertEquals(8, inventory.Available_Quantity__c);
        System.assertEquals(0, inventory.Reserved_Quantity__c);
    }

    @IsTest
    static void cancelBackorderedOrderMarksCancelled() {
        FulfillmentTestDataFactory.Scenario scenario = FulfillmentTestDataFactory.buildScenario(
            'North',
            5,
            1,
            'Pending'
        );
        InventoryReservationService.reserveOrder(scenario.order.Id);
        System.assertEquals('Backordered', FulfillmentTestDataFactory.reloadOrder(scenario.order.Id).Fulfillment_Status__c);

        Test.startTest();
        publishEvent(scenario.order.Id, null, 'CANCEL', 'corr-backorder-cancel');
        Test.stopTest();

        Order order = FulfillmentTestDataFactory.reloadOrder(scenario.order.Id);
        System.assertEquals('Cancelled', order.Fulfillment_Status__c);
        System.assertEquals(null, order.Backorder_Reason__c);
        System.assertEquals(
            'Pending',
            FulfillmentTestDataFactory.reloadOrderItem(scenario.orderItem.Id).Reservation_Status__c
        );
        Inventory_Item__c inventory = FulfillmentTestDataFactory.reloadInventory(scenario.inventory.Id);
        System.assertEquals(1, inventory.Available_Quantity__c);
        System.assertEquals(0, inventory.Reserved_Quantity__c);
    }

    @IsTest
    static void cancelPendingOrderMarksCancelledWithoutInventoryChange() {
        FulfillmentTestDataFactory.Scenario scenario = FulfillmentTestDataFactory.buildScenario(
            'North',
            5,
            20,
            'Pending'
        );

        Test.startTest();
        publishEvent(scenario.order.Id, null, 'CANCEL', 'corr-pending-cancel');
        Test.stopTest();

        System.assertEquals('Cancelled', FulfillmentTestDataFactory.reloadOrder(scenario.order.Id).Fulfillment_Status__c);
        System.assertEquals(20, FulfillmentTestDataFactory.reloadInventory(scenario.inventory.Id).Available_Quantity__c);
    }

    @IsTest
    static void invalidAndMissingOrderIdsAreIgnored() {
        Account account = FulfillmentTestDataFactory.createAccount();

        Test.startTest();
        publishEvent(null, null, 'SHIP', 'corr-invalid');
        publishEvent(account.Id, null, 'SHIP', 'corr-missing');
        EventBus.publish(new Order_Fulfillment_Event__e(
            Order_Id__c = 'not-an-id',
            Action__c = 'CANCEL',
            Correlation_Id__c = 'corr-malformed'
        ));
        Test.getEventBus().deliver();
        Test.stopTest();

        System.assertEquals(
            0,
            [SELECT COUNT() FROM Fulfillment_Audit__c WHERE Event_Type__c = 'Shipped']
        );
    }

    @IsTest
    static void shipWithoutAssignedWarehouseIsIgnored() {
        FulfillmentTestDataFactory.Scenario scenario = FulfillmentTestDataFactory.buildScenario(
            'North',
            5,
            20,
            'Pending'
        );
        update new Order(
            Id = scenario.order.Id,
            Fulfillment_Status__c = 'Reserved',
            Assigned_Warehouse__c = null
        );

        Test.startTest();
        publishEvent(scenario.order.Id, null, 'SHIP', 'corr-no-warehouse');
        Test.stopTest();

        System.assertEquals('Reserved', FulfillmentTestDataFactory.reloadOrder(scenario.order.Id).Fulfillment_Status__c);
        System.assertEquals(20, FulfillmentTestDataFactory.reloadInventory(scenario.inventory.Id).Available_Quantity__c);
    }

    @IsTest
    static void bulkShipEventsAreProcessedTogether() {
        FulfillmentTestDataFactory.Scenario first = reservedScenario('North', 2, 10);
        FulfillmentTestDataFactory.Scenario second = reservedScenario('North', 3, 10);

        Test.startTest();
        EventBus.publish(new List<Order_Fulfillment_Event__e>{
            new Order_Fulfillment_Event__e(
                Order_Id__c = String.valueOf(first.order.Id),
                Action__c = 'SHIP',
                Correlation_Id__c = 'corr-bulk-1'
            ),
            new Order_Fulfillment_Event__e(
                Order_Id__c = String.valueOf(second.order.Id),
                Action__c = 'SHIP',
                Correlation_Id__c = 'corr-bulk-2'
            )
        });
        Test.getEventBus().deliver();
        Test.stopTest();

        System.assertEquals('Shipped', FulfillmentTestDataFactory.reloadOrder(first.order.Id).Fulfillment_Status__c);
        System.assertEquals('Shipped', FulfillmentTestDataFactory.reloadOrder(second.order.Id).Fulfillment_Status__c);
        System.assertEquals(
            'Fulfilled',
            FulfillmentTestDataFactory.reloadOrderItem(first.orderItem.Id).Reservation_Status__c
        );
        System.assertEquals(
            'Fulfilled',
            FulfillmentTestDataFactory.reloadOrderItem(second.orderItem.Id).Reservation_Status__c
        );
    }

    @IsTest
    static void pickingOrderCanBeShipped() {
        FulfillmentTestDataFactory.Scenario scenario = reservedScenario('North', 2, 10);
        update new Order(Id = scenario.order.Id, Fulfillment_Status__c = 'Picking');

        Test.startTest();
        publishEvent(scenario.order.Id, scenario.warehouse.Id, 'SHIP', 'corr-picking');
        Test.stopTest();

        System.assertEquals('Shipped', FulfillmentTestDataFactory.reloadOrder(scenario.order.Id).Fulfillment_Status__c);
    }
}
