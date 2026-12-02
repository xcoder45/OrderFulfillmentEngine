@IsTest
private class FulfillmentTriggerHandlerTest {
    private class TrackingHandler extends FulfillmentTriggerHandler {
        public Integer beforeInsertCount = 0;
        public Integer beforeUpdateCount = 0;
        public Integer beforeDeleteCount = 0;
        public Integer afterInsertCount = 0;
        public Integer afterUpdateCount = 0;
        public Integer afterDeleteCount = 0;
        public Integer afterUndeleteCount = 0;

        public override String getName() {
            return 'TrackingHandler';
        }

        public override void beforeInsert() {
            beforeInsertCount++;
        }

        public override void beforeUpdate() {
            beforeUpdateCount++;
        }

        public override void beforeDelete() {
            beforeDeleteCount++;
        }

        public override void afterInsert() {
            afterInsertCount++;
        }

        public override void afterUpdate() {
            afterUpdateCount++;
        }

        public override void afterDelete() {
            afterDeleteCount++;
        }

        public override void afterUndelete() {
            afterUndeleteCount++;
        }
    }

    @IsTest
    static void bypassRegistryControlsHandlerExecution() {
        FulfillmentTriggerHandler.reset();
        TrackingHandler handler = new TrackingHandler();

        System.assertEquals(false, FulfillmentTriggerHandler.isBypassed('TrackingHandler'));
        FulfillmentTriggerHandler.bypass('TrackingHandler');
        System.assertEquals(true, FulfillmentTriggerHandler.isBypassed('TrackingHandler'));

        handler.run();
        System.assertEquals(0, handler.afterUpdateCount);

        FulfillmentTriggerHandler.clearBypass('TrackingHandler');
        System.assertEquals(false, FulfillmentTriggerHandler.isBypassed('TrackingHandler'));
        FulfillmentTriggerHandler.reset();
    }

    @IsTest
    static void clearAllBypassesClearsEveryHandler() {
        FulfillmentTriggerHandler.reset();
        FulfillmentTriggerHandler.bypass('HandlerA');
        FulfillmentTriggerHandler.bypass('HandlerB');
        FulfillmentTriggerHandler.bypass('   ');

        FulfillmentTriggerHandler.clearAllBypasses();

        System.assertEquals(false, FulfillmentTriggerHandler.isBypassed('HandlerA'));
        System.assertEquals(false, FulfillmentTriggerHandler.isBypassed('HandlerB'));
    }

    @IsTest
    static void maxLoopCountRegistrationIgnoresInvalidValues() {
        FulfillmentTriggerHandler.reset();
        FulfillmentTriggerHandler.setMaxLoopCount('TrackingHandler', 0);
        FulfillmentTriggerHandler.setMaxLoopCount('TrackingHandler', -1);
        FulfillmentTriggerHandler.setMaxLoopCount(null, 2);
        FulfillmentTriggerHandler.setMaxLoopCount('TrackingHandler', null);

        TrackingHandler handler = new TrackingHandler();
        handler.run();
        System.assertEquals(0, handler.afterUpdateCount);
    }

    @IsTest
    static void runOutsideTriggerContextIsNoOp() {
        FulfillmentTriggerHandler.reset();
        TrackingHandler handler = new TrackingHandler();
        handler.run();

        System.assertEquals(0, handler.beforeInsertCount);
        System.assertEquals(0, handler.beforeUpdateCount);
        System.assertEquals(0, handler.beforeDeleteCount);
        System.assertEquals(0, handler.afterInsertCount);
        System.assertEquals(0, handler.afterUpdateCount);
        System.assertEquals(0, handler.afterDeleteCount);
        System.assertEquals(0, handler.afterUndeleteCount);
    }

    @IsTest
    static void virtualHooksCanBeInvokedDirectly() {
        TrackingHandler handler = new TrackingHandler();

        handler.beforeInsert();
        handler.beforeUpdate();
        handler.beforeDelete();
        handler.afterInsert();
        handler.afterUpdate();
        handler.afterDelete();
        handler.afterUndelete();

        System.assertEquals(1, handler.beforeInsertCount);
        System.assertEquals(1, handler.beforeUpdateCount);
        System.assertEquals(1, handler.beforeDeleteCount);
        System.assertEquals(1, handler.afterInsertCount);
        System.assertEquals(1, handler.afterUpdateCount);
        System.assertEquals(1, handler.afterDeleteCount);
        System.assertEquals(1, handler.afterUndeleteCount);
    }

    @IsTest
    static void bypassPreventsOrderReservation() {
        FulfillmentTestDataFactory.Scenario scenario = FulfillmentTestDataFactory.buildScenario(
            'North',
            5,
            20,
            null
        );
        FulfillmentTriggerHandler.reset();
        FulfillmentTriggerHandler.bypass('OrderTriggerHandler');

        Test.startTest();
        update new Order(Id = scenario.order.Id, Fulfillment_Status__c = 'Pending');
        Test.stopTest();

        Order reloaded = FulfillmentTestDataFactory.reloadOrder(scenario.order.Id);
        System.assertEquals('Pending', reloaded.Fulfillment_Status__c);
        System.assertEquals(null, reloaded.Assigned_Warehouse__c);
        FulfillmentTriggerHandler.clearAllBypasses();
    }

    @IsTest
    static void zeroLoopLimitPreventsOrderReservation() {
        FulfillmentTestDataFactory.Scenario scenario = FulfillmentTestDataFactory.buildScenario(
            'North',
            5,
            20,
            null
        );
        FulfillmentTriggerHandler.reset();
        FulfillmentTriggerHandler.setMaxLoopCount('OrderTriggerHandler', 0);

        Test.startTest();
        update new Order(Id = scenario.order.Id, Fulfillment_Status__c = 'Pending');
        Test.stopTest();

        Order reloaded = FulfillmentTestDataFactory.reloadOrder(scenario.order.Id);
        System.assertEquals('Pending', reloaded.Fulfillment_Status__c);
        FulfillmentTriggerHandler.reset();
    }
}
