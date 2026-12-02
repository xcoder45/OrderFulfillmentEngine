@IsTest
private class InventoryReservationServiceTest {
    @IsTest
    static void prefersRegionalWarehouseByPriority() {
        Product2 product = FulfillmentTestDataFactory.createProduct();
        PricebookEntry entry = FulfillmentTestDataFactory.createPricebookEntry(product.Id);
        Warehouse__c secondary = FulfillmentTestDataFactory.createWarehouse('North', 5);
        Warehouse__c primary = FulfillmentTestDataFactory.createWarehouse('North', 1);
        Inventory_Item__c secondaryStock = FulfillmentTestDataFactory.createInventory(
            secondary.Id,
            product.Id,
            50,
            3
        );
        Inventory_Item__c primaryStock = FulfillmentTestDataFactory.createInventory(
            primary.Id,
            product.Id,
            50,
            3
        );

        Order order = FulfillmentTestDataFactory.createOrder('North', 'Pending');
        OrderItem item = FulfillmentTestDataFactory.createOrderItem(
            order.Id,
            product.Id,
            entry.Id,
            10,
            'Pending'
        );

        Test.startTest();
        InventoryReservationService.ReservationResult result =
            InventoryReservationService.reserveOrder(order.Id);
        Test.stopTest();

        System.assert(result.success, result.message);
        System.assertEquals(primary.Id, result.warehouseId);

        Order reloaded = FulfillmentTestDataFactory.reloadOrder(order.Id);
        System.assertEquals('Reserved', reloaded.Fulfillment_Status__c);
        System.assertEquals(primary.Id, reloaded.Assigned_Warehouse__c);
        System.assertEquals('Reserved', FulfillmentTestDataFactory.reloadOrderItem(item.Id).Reservation_Status__c);

        Inventory_Item__c primaryAfter = FulfillmentTestDataFactory.reloadInventory(primaryStock.Id);
        Inventory_Item__c secondaryAfter = FulfillmentTestDataFactory.reloadInventory(secondaryStock.Id);
        System.assertEquals(40, primaryAfter.Available_Quantity__c);
        System.assertEquals(10, primaryAfter.Reserved_Quantity__c);
        System.assertEquals(50, secondaryAfter.Available_Quantity__c);
        System.assertEquals(0, secondaryAfter.Reserved_Quantity__c);

        List<Fulfillment_Audit__c> audits = [
            SELECT Id, Event_Type__c, Details__c, Warehouse__c
            FROM Fulfillment_Audit__c
            WHERE Order__c = :order.Id AND Event_Type__c = 'Inventory_Reserved'
        ];
        System.assertEquals(1, audits.size());
        System.assertEquals(primary.Id, audits[0].Warehouse__c);
        System.assert(audits[0].Details__c.contains(reloaded.OrderNumber));
    }

    @IsTest
    static void regionalWarehouseBeatsHigherPriorityGlobalWarehouse() {
        Product2 product = FulfillmentTestDataFactory.createProduct();
        PricebookEntry entry = FulfillmentTestDataFactory.createPricebookEntry(product.Id);
        Warehouse__c regional = FulfillmentTestDataFactory.createWarehouse('North', 9);
        Warehouse__c globalWarehouse = FulfillmentTestDataFactory.createWarehouse('Global', 1);
        FulfillmentTestDataFactory.createInventory(regional.Id, product.Id, 20, 3);
        FulfillmentTestDataFactory.createInventory(globalWarehouse.Id, product.Id, 20, 3);

        Order order = FulfillmentTestDataFactory.createOrder('North', 'Pending');
        FulfillmentTestDataFactory.createOrderItem(order.Id, product.Id, entry.Id, 6, 'Pending');

        InventoryReservationService.ReservationResult result =
            InventoryReservationService.reserveOrder(order.Id);

        System.assert(result.success, result.message);
        System.assertEquals(regional.Id, result.warehouseId);
    }

    @IsTest
    static void globalWarehouseProvidesFallback() {
        Product2 product = FulfillmentTestDataFactory.createProduct();
        PricebookEntry entry = FulfillmentTestDataFactory.createPricebookEntry(product.Id);
        Warehouse__c globalWarehouse = FulfillmentTestDataFactory.createWarehouse('Global', 3);
        FulfillmentTestDataFactory.createInventory(globalWarehouse.Id, product.Id, 15, 3);

        Order order = FulfillmentTestDataFactory.createOrder('East', 'Pending');
        FulfillmentTestDataFactory.createOrderItem(order.Id, product.Id, entry.Id, 4, 'Pending');

        InventoryReservationService.ReservationResult result =
            InventoryReservationService.reserveOrder(order.Id);

        System.assert(result.success, result.message);
        System.assertEquals(globalWarehouse.Id, result.warehouseId);
    }

    @IsTest
    static void backordersWhenNoSingleWarehouseHasAllLines() {
        Product2 firstProduct = FulfillmentTestDataFactory.createProduct();
        Product2 secondProduct = FulfillmentTestDataFactory.createProduct();
        PricebookEntry firstEntry = FulfillmentTestDataFactory.createPricebookEntry(firstProduct.Id);
        PricebookEntry secondEntry = FulfillmentTestDataFactory.createPricebookEntry(secondProduct.Id);

        Warehouse__c firstWarehouse = FulfillmentTestDataFactory.createWarehouse('North', 1);
        Warehouse__c secondWarehouse = FulfillmentTestDataFactory.createWarehouse('North', 2);
        Inventory_Item__c firstStock = FulfillmentTestDataFactory.createInventory(
            firstWarehouse.Id,
            firstProduct.Id,
            25,
            3
        );
        Inventory_Item__c secondStock = FulfillmentTestDataFactory.createInventory(
            secondWarehouse.Id,
            secondProduct.Id,
            25,
            3
        );

        Order order = FulfillmentTestDataFactory.createOrder('North', 'Pending');
        OrderItem firstItem = FulfillmentTestDataFactory.createOrderItem(
            order.Id,
            firstProduct.Id,
            firstEntry.Id,
            5,
            'Pending'
        );
        OrderItem secondItem = FulfillmentTestDataFactory.createOrderItem(
            order.Id,
            secondProduct.Id,
            secondEntry.Id,
            5,
            'Pending'
        );

        Test.startTest();
        InventoryReservationService.ReservationResult result =
            InventoryReservationService.reserveOrder(order.Id);
        Test.stopTest();

        System.assertEquals(false, result.success);
        Order reloaded = FulfillmentTestDataFactory.reloadOrder(order.Id);
        System.assertEquals('Backordered', reloaded.Fulfillment_Status__c);
        System.assertEquals(null, reloaded.Assigned_Warehouse__c);
        System.assert(reloaded.Backorder_Reason__c.contains('No single eligible warehouse'));

        System.assertEquals('Backordered', FulfillmentTestDataFactory.reloadOrderItem(firstItem.Id).Reservation_Status__c);
        System.assertEquals('Backordered', FulfillmentTestDataFactory.reloadOrderItem(secondItem.Id).Reservation_Status__c);
        System.assertEquals(25, FulfillmentTestDataFactory.reloadInventory(firstStock.Id).Available_Quantity__c);
        System.assertEquals(25, FulfillmentTestDataFactory.reloadInventory(secondStock.Id).Available_Quantity__c);

        List<Fulfillment_Audit__c> audits = [
            SELECT Id, Event_Type__c
            FROM Fulfillment_Audit__c
            WHERE Order__c = :order.Id AND Event_Type__c = 'Backorder_Created'
        ];
        System.assertEquals(1, audits.size());
    }

    @IsTest
    static void backordersWhenStockIsInsufficient() {
        FulfillmentTestDataFactory.Scenario scenario = FulfillmentTestDataFactory.buildScenario(
            'North',
            5,
            3,
            'Pending'
        );

        Test.startTest();
        InventoryReservationService.ReservationResult result =
            InventoryReservationService.reserveOrder(scenario.order.Id);
        Test.stopTest();

        System.assertEquals(false, result.success);
        System.assert(result.message.contains('Insufficient stock'));

        Order reloaded = FulfillmentTestDataFactory.reloadOrder(scenario.order.Id);
        System.assertEquals('Backordered', reloaded.Fulfillment_Status__c);
        System.assert(reloaded.Backorder_Reason__c.contains('Insufficient stock'));
        System.assertEquals('Backordered', FulfillmentTestDataFactory.reloadOrderItem(scenario.orderItem.Id).Reservation_Status__c);
        System.assertEquals(3, FulfillmentTestDataFactory.reloadInventory(scenario.inventory.Id).Available_Quantity__c);
        System.assertEquals(0, FulfillmentTestDataFactory.reloadInventory(scenario.inventory.Id).Reserved_Quantity__c);
    }

    @IsTest
    static void inactiveWarehouseIsNotEligible() {
        Product2 product = FulfillmentTestDataFactory.createProduct();
        PricebookEntry entry = FulfillmentTestDataFactory.createPricebookEntry(product.Id);
        Warehouse__c warehouse = FulfillmentTestDataFactory.createWarehouse('WH-INACTIVE', 'North', 1, false);
        FulfillmentTestDataFactory.createInventory(warehouse.Id, product.Id, 50, 3);

        Order order = FulfillmentTestDataFactory.createOrder('North', 'Pending');
        FulfillmentTestDataFactory.createOrderItem(order.Id, product.Id, entry.Id, 5, 'Pending');

        InventoryReservationService.ReservationResult result =
            InventoryReservationService.reserveOrder(order.Id);

        System.assertEquals(false, result.success);
        System.assertEquals('Backordered', FulfillmentTestDataFactory.reloadOrder(order.Id).Fulfillment_Status__c);
    }

    @IsTest
    static void warehouseOutsideRegionIsNotEligible() {
        Product2 product = FulfillmentTestDataFactory.createProduct();
        PricebookEntry entry = FulfillmentTestDataFactory.createPricebookEntry(product.Id);
        Warehouse__c warehouse = FulfillmentTestDataFactory.createWarehouse('South', 1);
        FulfillmentTestDataFactory.createInventory(warehouse.Id, product.Id, 50, 3);

        Order order = FulfillmentTestDataFactory.createOrder('North', 'Pending');
        FulfillmentTestDataFactory.createOrderItem(order.Id, product.Id, entry.Id, 5, 'Pending');

        InventoryReservationService.ReservationResult result =
            InventoryReservationService.reserveOrder(order.Id);

        System.assertEquals(false, result.success);
        System.assertEquals('Backordered', FulfillmentTestDataFactory.reloadOrder(order.Id).Fulfillment_Status__c);
    }

    @IsTest
    static void bulkOrdersConsumeSharedInventory() {
        Product2 product = FulfillmentTestDataFactory.createProduct();
        PricebookEntry entry = FulfillmentTestDataFactory.createPricebookEntry(product.Id);
        Warehouse__c warehouse = FulfillmentTestDataFactory.createWarehouse('North', 1);
        Inventory_Item__c stock = FulfillmentTestDataFactory.createInventory(
            warehouse.Id,
            product.Id,
            100,
            3
        );

        Set<Id> orderIds = new Set<Id>();
        List<Id> orderItemIds = new List<Id>();
        for (Integer i = 0; i < 3; i++) {
            Order order = FulfillmentTestDataFactory.createOrder('North', 'Pending');
            OrderItem item = FulfillmentTestDataFactory.createOrderItem(
                order.Id,
                product.Id,
                entry.Id,
                10,
                'Pending'
            );
            orderIds.add(order.Id);
            orderItemIds.add(item.Id);
        }

        Test.startTest();
        List<InventoryReservationService.ReservationResult> results =
            InventoryReservationService.reserveOrders(orderIds);
        Test.stopTest();

        System.assertEquals(3, results.size());
        for (InventoryReservationService.ReservationResult result : results) {
            System.assert(result.success, result.message);
            System.assertEquals(warehouse.Id, result.warehouseId);
        }
        for (Id orderItemId : orderItemIds) {
            System.assertEquals('Reserved', FulfillmentTestDataFactory.reloadOrderItem(orderItemId).Reservation_Status__c);
        }

        Inventory_Item__c inventory = FulfillmentTestDataFactory.reloadInventory(stock.Id);
        System.assertEquals(70, inventory.Available_Quantity__c);
        System.assertEquals(30, inventory.Reserved_Quantity__c);
    }

    @IsTest
    static void lowStockAlertIsPublishedAndAudited() {
        FulfillmentTestDataFactory.Scenario scenario = FulfillmentTestDataFactory.buildScenario(
            'North',
            8,
            15,
            10,
            'Pending'
        );

        Test.startTest();
        InventoryReservationService.reserveOrder(scenario.order.Id);
        Test.getEventBus().deliver();
        Test.stopTest();

        Inventory_Item__c inventory = FulfillmentTestDataFactory.reloadInventory(scenario.inventory.Id);
        System.assertEquals(7, inventory.Available_Quantity__c);

        List<Fulfillment_Audit__c> audits = [
            SELECT Id, Event_Type__c, Details__c, Warehouse__c
            FROM Fulfillment_Audit__c
            WHERE Event_Type__c = 'Low_Stock_Alert'
        ];
        System.assertEquals(1, audits.size());
        System.assertEquals(scenario.warehouse.Id, audits[0].Warehouse__c);
        System.assert(audits[0].Details__c.contains(scenario.product.Name));
    }

    @IsTest
    static void lowStockAlertsCanBeDisabled() {
        FulfillmentTestDataFactory.Scenario scenario = FulfillmentTestDataFactory.buildScenario(
            'North',
            8,
            15,
            10,
            'Pending'
        );

        InventoryReservationService.alertsEnabledOverride = false;
        try {
            Test.startTest();
            InventoryReservationService.reserveOrder(scenario.order.Id);
            Test.getEventBus().deliver();
            Test.stopTest();
        } finally {
            InventoryReservationService.alertsEnabledOverride = null;
        }

        List<Fulfillment_Audit__c> audits = [
            SELECT Id
            FROM Fulfillment_Audit__c
            WHERE Event_Type__c = 'Low_Stock_Alert'
        ];
        System.assertEquals(0, audits.size());
    }

    @IsTest
    static void alreadyReservedOrderIsReportedWithoutChanges() {
        FulfillmentTestDataFactory.Scenario scenario = FulfillmentTestDataFactory.buildScenario(
            'North',
            5,
            10,
            'Pending'
        );
        InventoryReservationService.reserveOrder(scenario.order.Id);

        Test.startTest();
        InventoryReservationService.ReservationResult result =
            InventoryReservationService.reserveOrder(scenario.order.Id);
        Test.stopTest();

        System.assert(result.success);
        System.assert(result.message.contains('already reserved'));
        Inventory_Item__c inventory = FulfillmentTestDataFactory.reloadInventory(scenario.inventory.Id);
        System.assertEquals(5, inventory.Available_Quantity__c);
        System.assertEquals(5, inventory.Reserved_Quantity__c);
    }

    @IsTest
    static void shippedAndCancelledOrdersAreRejected() {
        FulfillmentTestDataFactory.Scenario shipped = FulfillmentTestDataFactory.buildScenario(
            'North',
            1,
            10,
            'Shipped'
        );
        FulfillmentTestDataFactory.Scenario cancelled = FulfillmentTestDataFactory.buildScenario(
            'North',
            1,
            10,
            'Cancelled'
        );
        FulfillmentTestDataFactory.Scenario delivered = FulfillmentTestDataFactory.buildScenario(
            'North',
            1,
            10,
            'Delivered'
        );

        System.assertEquals(false, InventoryReservationService.reserveOrder(shipped.order.Id).success);
        System.assertEquals(false, InventoryReservationService.reserveOrder(cancelled.order.Id).success);
        System.assertEquals(false, InventoryReservationService.reserveOrder(delivered.order.Id).success);
    }

    @IsTest
    static void nullAndEmptyInputsAreHandled() {
        System.assertEquals(false, InventoryReservationService.reserveOrder(null).success);
        System.assertEquals(0, InventoryReservationService.reserveOrders(null).size());
        System.assertEquals(0, InventoryReservationService.reserveOrders(new Set<Id>()).size());
    }

    @IsTest
    static void inaccessibleOrderIsReported() {
        Account account = FulfillmentTestDataFactory.createAccount();

        InventoryReservationService.ReservationResult result =
            InventoryReservationService.reserveOrder(account.Id);

        System.assertEquals(false, result.success);
        System.assert(result.message.contains('not found'));
        System.assertEquals(null, result.orderId);
        System.assertEquals(null, result.warehouseId);
    }

    @IsTest
    static void orderWithoutLineItemsIsBackordered() {
        Order order = FulfillmentTestDataFactory.createOrder('North', 'Pending');

        InventoryReservationService.ReservationResult result =
            InventoryReservationService.reserveOrder(order.Id);

        System.assertEquals(false, result.success);
        Order reloaded = FulfillmentTestDataFactory.reloadOrder(order.Id);
        System.assertEquals('Backordered', reloaded.Fulfillment_Status__c);
        System.assert(reloaded.Backorder_Reason__c.contains('no line items'));
    }

    @IsTest
    static void orderWithOnlyReservedItemsSkipsReservation() {
        FulfillmentTestDataFactory.Scenario scenario = FulfillmentTestDataFactory.buildScenario(
            'North',
            5,
            20,
            'Pending'
        );
        update new OrderItem(Id = scenario.orderItem.Id, Reservation_Status__c = 'Reserved');

        InventoryReservationService.ReservationResult result =
            InventoryReservationService.reserveOrder(scenario.order.Id);

        System.assert(result.success);
        System.assert(result.message.contains('No pending quantity'));
        System.assertEquals(20, FulfillmentTestDataFactory.reloadInventory(scenario.inventory.Id).Available_Quantity__c);
    }
}
