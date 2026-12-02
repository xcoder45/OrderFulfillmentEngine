@IsTest
private class LowStockAlertTriggerHandlerTest {
    @IsTest
    static void lowStockEventCreatesAuditForWarehouse() {
        FulfillmentTestDataFactory.Scenario scenario = FulfillmentTestDataFactory.buildScenario(
            'North',
            1,
            10,
            'Pending'
        );

        Test.startTest();
        EventBus.publish(new Low_Stock_Alert__e(
            Inventory_Item_Id__c = String.valueOf(scenario.inventory.Id),
            Product_Name__c = scenario.product.Name,
            Warehouse_Code__c = scenario.warehouse.Code__c,
            Remaining_Qty__c = 2
        ));
        Test.getEventBus().deliver();
        Test.stopTest();

        List<Fulfillment_Audit__c> audits = [
            SELECT Id, Event_Type__c, Details__c, Warehouse__c
            FROM Fulfillment_Audit__c
            WHERE Warehouse__c = :scenario.warehouse.Id
            AND Event_Type__c = 'Low_Stock_Alert'
        ];
        System.assertEquals(1, audits.size());
        System.assert(audits[0].Details__c.contains(scenario.product.Name));
        System.assert(audits[0].Details__c.contains('Remaining available quantity: 2'));
    }

    @IsTest
    static void invalidInventoryIdStillCreatesAudit() {
        Integer beforeCount = [
            SELECT COUNT()
            FROM Fulfillment_Audit__c
            WHERE Event_Type__c = 'Low_Stock_Alert'
            AND Warehouse__c = null
        ];

        Test.startTest();
        EventBus.publish(new Low_Stock_Alert__e(
            Inventory_Item_Id__c = 'not-an-id',
            Product_Name__c = 'Unknown Product',
            Warehouse_Code__c = 'WH-UNKNOWN',
            Remaining_Qty__c = 0
        ));
        Test.getEventBus().deliver();
        Test.stopTest();

        Integer afterCount = [
            SELECT COUNT()
            FROM Fulfillment_Audit__c
            WHERE Event_Type__c = 'Low_Stock_Alert'
            AND Warehouse__c = null
        ];
        System.assertEquals(beforeCount + 1, afterCount);
    }

    @IsTest
    static void missingInventoryIdIsTolerated() {
        Integer beforeCount = [
            SELECT COUNT()
            FROM Fulfillment_Audit__c
            WHERE Event_Type__c = 'Low_Stock_Alert'
            AND Warehouse__c = null
        ];

        Test.startTest();
        EventBus.publish(new Low_Stock_Alert__e(
            Product_Name__c = 'Orphan Product',
            Warehouse_Code__c = 'WH-ORPHAN',
            Remaining_Qty__c = 1
        ));
        Test.getEventBus().deliver();
        Test.stopTest();

        Integer afterCount = [
            SELECT COUNT()
            FROM Fulfillment_Audit__c
            WHERE Event_Type__c = 'Low_Stock_Alert'
            AND Warehouse__c = null
        ];
        System.assertEquals(beforeCount + 1, afterCount);
    }
}
