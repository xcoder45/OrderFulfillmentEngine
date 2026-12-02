@IsTest
private class OrderConsoleControllerTest {
    private static Boolean containsOrder(List<OrderConsoleController.OrderRow> rows, Id orderId) {
        for (OrderConsoleController.OrderRow row : rows) {
            if (row.id == orderId) {
                return true;
            }
        }
        return false;
    }

    private static Boolean containsAudit(List<OrderConsoleController.AuditRow> rows, String eventType) {
        for (OrderConsoleController.AuditRow row : rows) {
            if (row.eventType == eventType) {
                return true;
            }
        }
        return false;
    }

    private static FulfillmentTestDataFactory.Scenario reservedScenario() {
        FulfillmentTestDataFactory.Scenario scenario = FulfillmentTestDataFactory.buildScenario(
            'North',
            4,
            10,
            'Pending'
        );
        InventoryReservationService.reserveOrder(scenario.order.Id);
        return scenario;
    }

    @IsTest
    static void kpisCountReservedBackorderedAndShippedOrders() {
        OrderConsoleController.KpiSummary before = OrderConsoleController.getKpis();

        FulfillmentTestDataFactory.Scenario reserved = FulfillmentTestDataFactory.buildScenario(
            'North',
            2,
            10,
            'Pending'
        );
        InventoryReservationService.reserveOrder(reserved.order.Id);

        FulfillmentTestDataFactory.Scenario backordered = FulfillmentTestDataFactory.buildScenario(
            'North',
            5,
            1,
            'Pending'
        );
        InventoryReservationService.reserveOrder(backordered.order.Id);

        FulfillmentTestDataFactory.buildScenario('North', 1, 10, 'Shipped');

        OrderConsoleController.KpiSummary after = OrderConsoleController.getKpis();
        System.assert(after.reserved >= before.reserved + 1);
        System.assert(after.backordered >= before.backordered + 1);
        System.assert(after.shipped >= before.shipped + 1);
    }

    @IsTest
    static void activeOrdersSupportAllAndStatusFilters() {
        FulfillmentTestDataFactory.Scenario scenario = reservedScenario();

        List<OrderConsoleController.OrderRow> allRows = OrderConsoleController.getActiveOrders('All');
        List<OrderConsoleController.OrderRow> reservedRows = OrderConsoleController.getActiveOrders('Reserved');
        List<OrderConsoleController.OrderRow> pendingRows = OrderConsoleController.getActiveOrders('Pending');
        List<OrderConsoleController.OrderRow> defaultRows = OrderConsoleController.getActiveOrders(null);

        System.assert(containsOrder(allRows, scenario.order.Id));
        System.assert(containsOrder(reservedRows, scenario.order.Id));
        System.assertEquals(false, containsOrder(pendingRows, scenario.order.Id));
        System.assert(containsOrder(defaultRows, scenario.order.Id));
    }

    @IsTest
    static void invalidStatusFilterIsRejected() {
        try {
            OrderConsoleController.getActiveOrders('Unknown');
            System.assert(false, 'Expected an AuraHandledException.');
        } catch (AuraHandledException ex) {
            System.assert(ex.getMessage().contains('Unsupported fulfillment status filter'));
        }
    }

    @IsTest
    static void auditTimelineSupportsOrderAndGlobalViews() {
        FulfillmentTestDataFactory.Scenario scenario = reservedScenario();

        List<OrderConsoleController.AuditRow> orderAudits =
            OrderConsoleController.getAuditTimeline(scenario.order.Id);
        System.assert(containsAudit(orderAudits, 'Inventory_Reserved'));

        List<OrderConsoleController.AuditRow> globalAudits =
            OrderConsoleController.getAuditTimeline(null);
        System.assert(containsAudit(globalAudits, 'Inventory_Reserved'));
    }

    @IsTest
    static void shipOrderPublishesEventAndUpdatesOrder() {
        FulfillmentTestDataFactory.Scenario scenario = reservedScenario();

        Test.startTest();
        String correlationId = OrderConsoleController.shipOrder(scenario.order.Id);
        Test.getEventBus().deliver();
        Test.stopTest();

        System.assert(correlationId.startsWith('SHIP-'));
        System.assertEquals('Shipped', FulfillmentTestDataFactory.reloadOrder(scenario.order.Id).Fulfillment_Status__c);
        System.assertEquals(
            'Fulfilled',
            FulfillmentTestDataFactory.reloadOrderItem(scenario.orderItem.Id).Reservation_Status__c
        );
    }

    @IsTest
    static void cancelOrderPublishesEventAndReleasesStock() {
        FulfillmentTestDataFactory.Scenario scenario = reservedScenario();

        Test.startTest();
        String correlationId = OrderConsoleController.cancelOrder(scenario.order.Id);
        Test.getEventBus().deliver();
        Test.stopTest();

        System.assert(correlationId.startsWith('CANCEL-'));
        System.assertEquals('Cancelled', FulfillmentTestDataFactory.reloadOrder(scenario.order.Id).Fulfillment_Status__c);
        Inventory_Item__c inventory = FulfillmentTestDataFactory.reloadInventory(scenario.inventory.Id);
        System.assertEquals(10, inventory.Available_Quantity__c);
        System.assertEquals(0, inventory.Reserved_Quantity__c);
    }

    @IsTest
    static void shipOrderRejectsInvalidStateAndMissingOrder() {
        FulfillmentTestDataFactory.Scenario scenario = FulfillmentTestDataFactory.buildScenario(
            'North',
            2,
            10,
            'Pending'
        );

        try {
            OrderConsoleController.shipOrder(scenario.order.Id);
            System.assert(false, 'Expected an AuraHandledException.');
        } catch (AuraHandledException ex) {
            System.assert(ex.getMessage().contains('Only reserved or picking'));
        }

        try {
            OrderConsoleController.shipOrder(null);
            System.assert(false, 'Expected an AuraHandledException.');
        } catch (AuraHandledException ex) {
            System.assert(ex.getMessage().contains('Order id is required'));
        }

        Account account = FulfillmentTestDataFactory.createAccount();
        try {
            OrderConsoleController.shipOrder(account.Id);
            System.assert(false, 'Expected an AuraHandledException.');
        } catch (AuraHandledException ex) {
            System.assert(ex.getMessage().contains('not found'));
        }
    }

    @IsTest
    static void cancelOrderRejectsFinalStatesAndMissingOrder() {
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

        try {
            OrderConsoleController.cancelOrder(shipped.order.Id);
            System.assert(false, 'Expected an AuraHandledException.');
        } catch (AuraHandledException ex) {
            System.assert(ex.getMessage().contains('cannot be cancelled'));
        }

        try {
            OrderConsoleController.cancelOrder(cancelled.order.Id);
            System.assert(false, 'Expected an AuraHandledException.');
        } catch (AuraHandledException ex) {
            System.assert(ex.getMessage().contains('cannot be cancelled'));
        }

        try {
            OrderConsoleController.cancelOrder(null);
            System.assert(false, 'Expected an AuraHandledException.');
        } catch (AuraHandledException ex) {
            System.assert(ex.getMessage().contains('Order id is required'));
        }

        Account account = FulfillmentTestDataFactory.createAccount();
        try {
            OrderConsoleController.cancelOrder(account.Id);
            System.assert(false, 'Expected an AuraHandledException.');
        } catch (AuraHandledException ex) {
            System.assert(ex.getMessage().contains('not found'));
        }
    }

    @IsTest
    static void shippedAndCancelledOrdersAreExcludedFromActiveQueue() {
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

        List<OrderConsoleController.OrderRow> active = OrderConsoleController.getActiveOrders('All');
        System.assertEquals(false, containsOrder(active, shipped.order.Id));
        System.assertEquals(false, containsOrder(active, cancelled.order.Id));
    }
}
