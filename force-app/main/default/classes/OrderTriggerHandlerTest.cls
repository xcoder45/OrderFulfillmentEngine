@IsTest
private class OrderTriggerHandlerTest {
    @IsTest
    static void pendingTransitionReservesOrder() {
        FulfillmentTestDataFactory.Scenario scenario = FulfillmentTestDataFactory.buildScenario(
            'North',
            5,
            20,
            null
        );

        Test.startTest();
        update new Order(Id = scenario.order.Id, Fulfillment_Status__c = 'Pending');
        Test.stopTest();

        Order order = FulfillmentTestDataFactory.reloadOrder(scenario.order.Id);
        OrderItem item = FulfillmentTestDataFactory.reloadOrderItem(scenario.orderItem.Id);
        Inventory_Item__c inventory = FulfillmentTestDataFactory.reloadInventory(scenario.inventory.Id);

        System.assertEquals('Reserved', order.Fulfillment_Status__c);
        System.assertEquals(scenario.warehouse.Id, order.Assigned_Warehouse__c);
        System.assertEquals('Reserved', item.Reservation_Status__c);
        System.assertEquals(15, inventory.Available_Quantity__c);
        System.assertEquals(5, inventory.Reserved_Quantity__c);
    }

    @IsTest
    static void activatedTransitionReservesOrder() {
        FulfillmentTestDataFactory.Scenario scenario = FulfillmentTestDataFactory.buildScenario(
            'South',
            3,
            12,
            null
        );

        Test.startTest();
        update new Order(Id = scenario.order.Id, Status = 'Activated');
        Test.stopTest();

        Order order = FulfillmentTestDataFactory.reloadOrder(scenario.order.Id);
        System.assertEquals('Reserved', order.Fulfillment_Status__c);
        System.assertEquals(scenario.warehouse.Id, order.Assigned_Warehouse__c);
    }

    @IsTest
    static void unrelatedOrderUpdateDoesNotReserve() {
        FulfillmentTestDataFactory.Scenario scenario = FulfillmentTestDataFactory.buildScenario(
            'West',
            4,
            20,
            null
        );

        Test.startTest();
        update new Order(Id = scenario.order.Id, Description = 'Customer requested expedited delivery.');
        Test.stopTest();

        Order order = FulfillmentTestDataFactory.reloadOrder(scenario.order.Id);
        Inventory_Item__c inventory = FulfillmentTestDataFactory.reloadInventory(scenario.inventory.Id);

        System.assertEquals(null, order.Fulfillment_Status__c);
        System.assertEquals(20, inventory.Available_Quantity__c);
        System.assertEquals(0, inventory.Reserved_Quantity__c);
    }

    @IsTest
    static void alreadyReservedOrderIsNotDoubleReserved() {
        FulfillmentTestDataFactory.Scenario scenario = FulfillmentTestDataFactory.buildScenario(
            'North',
            6,
            30,
            null
        );
        InventoryReservationService.reserveOrder(scenario.order.Id);

        Test.startTest();
        update new Order(Id = scenario.order.Id, Description = 'Post reservation update.');
        Test.stopTest();

        Inventory_Item__c inventory = FulfillmentTestDataFactory.reloadInventory(scenario.inventory.Id);
        System.assertEquals(24, inventory.Available_Quantity__c);
        System.assertEquals(6, inventory.Reserved_Quantity__c);
    }

    @IsTest
    static void bulkPendingTransitionsReserveEveryOrder() {
        List<FulfillmentTestDataFactory.Scenario> scenarios = new List<FulfillmentTestDataFactory.Scenario>();
        for (Integer i = 0; i < 3; i++) {
            scenarios.add(FulfillmentTestDataFactory.buildScenario('North', 5, 20, null));
        }

        List<Order> updates = new List<Order>();
        for (FulfillmentTestDataFactory.Scenario scenario : scenarios) {
            updates.add(new Order(Id = scenario.order.Id, Fulfillment_Status__c = 'Pending'));
        }

        Test.startTest();
        update updates;
        Test.stopTest();

        for (FulfillmentTestDataFactory.Scenario scenario : scenarios) {
            Order order = FulfillmentTestDataFactory.reloadOrder(scenario.order.Id);
            Inventory_Item__c inventory = FulfillmentTestDataFactory.reloadInventory(scenario.inventory.Id);
            System.assertEquals('Reserved', order.Fulfillment_Status__c);
            System.assertEquals(15, inventory.Available_Quantity__c);
            System.assertEquals(5, inventory.Reserved_Quantity__c);
        }
    }
}
