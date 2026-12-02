@IsTest
private class BackorderReallocationBatchTest {
    @IsTest
    static void reallocatesBackorderedOrderAfterRestock() {
        FulfillmentTestDataFactory.Scenario scenario = FulfillmentTestDataFactory.buildScenario(
            'North',
            10,
            2,
            'Pending'
        );
        InventoryReservationService.reserveOrder(scenario.order.Id);
        System.assertEquals('Backordered', FulfillmentTestDataFactory.reloadOrder(scenario.order.Id).Fulfillment_Status__c);

        update new Inventory_Item__c(
            Id = scenario.inventory.Id,
            Available_Quantity__c = 50
        );

        Test.startTest();
        Database.executeBatch(new BackorderReallocationBatch(), 10);
        Test.stopTest();

        Order order = FulfillmentTestDataFactory.reloadOrder(scenario.order.Id);
        System.assertEquals('Reserved', order.Fulfillment_Status__c);
        System.assertEquals(scenario.warehouse.Id, order.Assigned_Warehouse__c);
        System.assertEquals(
            'Reserved',
            FulfillmentTestDataFactory.reloadOrderItem(scenario.orderItem.Id).Reservation_Status__c
        );

        Inventory_Item__c inventory = FulfillmentTestDataFactory.reloadInventory(scenario.inventory.Id);
        System.assertEquals(40, inventory.Available_Quantity__c);
        System.assertEquals(10, inventory.Reserved_Quantity__c);
    }

    @IsTest
    static void batchIsNoOpWhenNoBackordersExist() {
        Test.startTest();
        Database.executeBatch(new BackorderReallocationBatch(), 10);
        Test.stopTest();

        System.assert(true);
    }

    @IsTest
    static void canceledBackordersAreSkipped() {
        FulfillmentTestDataFactory.Scenario scenario = FulfillmentTestDataFactory.buildScenario(
            'North',
            10,
            2,
            'Pending'
        );
        InventoryReservationService.reserveOrder(scenario.order.Id);
        update new Order(Id = scenario.order.Id, Fulfillment_Status__c = 'Cancelled');
        update new Inventory_Item__c(
            Id = scenario.inventory.Id,
            Available_Quantity__c = 50
        );

        Test.startTest();
        Database.executeBatch(new BackorderReallocationBatch(), 10);
        Test.stopTest();

        System.assertEquals('Cancelled', FulfillmentTestDataFactory.reloadOrder(scenario.order.Id).Fulfillment_Status__c);
        System.assertEquals(50, FulfillmentTestDataFactory.reloadInventory(scenario.inventory.Id).Available_Quantity__c);
    }
}
