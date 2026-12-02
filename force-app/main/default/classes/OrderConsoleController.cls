/**
 * Apex controller for the order fulfillment console LWC.
 * Actions publish Order_Fulfillment_Event__e; all state changes are performed
 * asynchronously by the event subscriber.
 */
public with sharing class OrderConsoleController {
    public class KpiSummary {
        @AuraEnabled
        public Integer reserved;
        @AuraEnabled
        public Integer backordered;
        @AuraEnabled
        public Integer shipped;

        public KpiSummary(Integer reserved, Integer backordered, Integer shipped) {
            this.reserved = reserved;
            this.backordered = backordered;
            this.shipped = shipped;
        }
    }

    public class OrderRow {
        @AuraEnabled
        public Id id;
        @AuraEnabled
        public String orderNumber;
        @AuraEnabled
        public String accountName;
        @AuraEnabled
        public String orderStatus;
        @AuraEnabled
        public String fulfillmentStatus;
        @AuraEnabled
        public String region;
        @AuraEnabled
        public String warehouseName;
        @AuraEnabled
        public Decimal totalAmount;
        @AuraEnabled
        public String backorderReason;
        @AuraEnabled
        public Datetime createdDate;
    }

    public class AuditRow {
        @AuraEnabled
        public Id id;
        @AuraEnabled
        public String eventType;
        @AuraEnabled
        public String details;
        @AuraEnabled
        public Datetime processedAt;
        @AuraEnabled
        public String warehouseCode;
        @AuraEnabled
        public String orderNumber;
    }

    private static final Set<String> ACTIVE_STATUSES = new Set<String>{
        'Pending', 'Reserved', 'Backordered', 'Picking'
    };
    private static final Set<String> ALLOWED_FILTERS = new Set<String>{
        'All', 'Pending', 'Reserved', 'Backordered', 'Picking', 'Shipped', 'Delivered', 'Cancelled'
    };

    @AuraEnabled
    public static KpiSummary getKpis() {
        Integer reserved = [SELECT COUNT() FROM Order WHERE Fulfillment_Status__c = 'Reserved' WITH USER_MODE];
        Integer backordered = [SELECT COUNT() FROM Order WHERE Fulfillment_Status__c = 'Backordered' WITH USER_MODE];
        Integer shipped = [SELECT COUNT() FROM Order WHERE Fulfillment_Status__c = 'Shipped' WITH USER_MODE];
        return new KpiSummary(reserved, backordered, shipped);
    }

    @AuraEnabled
    public static List<OrderRow> getActiveOrders(String statusFilter) {
        String filter = String.isBlank(statusFilter) ? 'All' : statusFilter.trim();
        if (!ALLOWED_FILTERS.contains(filter)) {
            throw auraError('Unsupported fulfillment status filter: ' + filter);
        }

        Set<String> statuses = new Set<String>();
        if (filter == 'All') {
            statuses.addAll(ACTIVE_STATUSES);
        } else {
            statuses.add(filter);
        }

        String query =
            'SELECT Id, OrderNumber, Account.Name, Status, Fulfillment_Status__c, Region__c, ' +
            'Assigned_Warehouse__r.Name, TotalAmount, Backorder_Reason__c, CreatedDate ' +
            'FROM Order WHERE Fulfillment_Status__c IN :statuses ' +
            'ORDER BY CreatedDate DESC LIMIT 100';

        List<OrderRow> rows = new List<OrderRow>();
        for (SObject record : Database.queryWithBinds(
            query,
            new Map<String, Object>{ 'statuses' => statuses },
            AccessLevel.USER_MODE
        )) {
            Order order = (Order) record;
            OrderRow row = new OrderRow();
            row.id = order.Id;
            row.orderNumber = order.OrderNumber;
            row.accountName = order.Account == null ? null : order.Account.Name;
            row.orderStatus = order.Status;
            row.fulfillmentStatus = order.Fulfillment_Status__c;
            row.region = order.Region__c;
            row.warehouseName = order.Assigned_Warehouse__r == null ? null : order.Assigned_Warehouse__r.Name;
            row.totalAmount = order.TotalAmount;
            row.backorderReason = order.Backorder_Reason__c;
            row.createdDate = order.CreatedDate;
            rows.add(row);
        }
        return rows;
    }

    @AuraEnabled
    public static List<AuditRow> getAuditTimeline(Id orderId) {
        List<Fulfillment_Audit__c> audits;
        if (orderId == null) {
            audits = [
                SELECT Id, Event_Type__c, Details__c, Processed_At__c,
                       Warehouse__r.Code__c, Order__r.OrderNumber
                FROM Fulfillment_Audit__c
                WITH USER_MODE
                ORDER BY Processed_At__c DESC
                LIMIT 25
            ];
        } else {
            audits = [
                SELECT Id, Event_Type__c, Details__c, Processed_At__c,
                       Warehouse__r.Code__c, Order__r.OrderNumber
                FROM Fulfillment_Audit__c
                WHERE Order__c = :orderId
                WITH USER_MODE
                ORDER BY Processed_At__c DESC
                LIMIT 25
            ];
        }

        List<AuditRow> rows = new List<AuditRow>();
        for (Fulfillment_Audit__c audit : audits) {
            AuditRow row = new AuditRow();
            row.id = audit.Id;
            row.eventType = audit.Event_Type__c;
            row.details = audit.Details__c;
            row.processedAt = audit.Processed_At__c;
            row.warehouseCode = audit.Warehouse__r == null ? null : audit.Warehouse__r.Code__c;
            row.orderNumber = audit.Order__r == null ? null : audit.Order__r.OrderNumber;
            rows.add(row);
        }
        return rows;
    }

    @AuraEnabled
    public static String shipOrder(Id orderId) {
        Order order = loadOrderForAction(orderId);
        if (order.Fulfillment_Status__c != 'Reserved' && order.Fulfillment_Status__c != 'Picking') {
            throw auraError('Only reserved or picking orders can be shipped.');
        }

        String correlationId = buildCorrelationId('SHIP', orderId);
        EventBus.publish(new Order_Fulfillment_Event__e(
            Order_Id__c = String.valueOf(orderId),
            Warehouse_Id__c = order.Assigned_Warehouse__c == null ? null : String.valueOf(order.Assigned_Warehouse__c),
            Action__c = 'SHIP',
            Correlation_Id__c = correlationId
        ));
        return correlationId;
    }

    @AuraEnabled
    public static String cancelOrder(Id orderId) {
        Order order = loadOrderForAction(orderId);
        if (order.Fulfillment_Status__c == 'Shipped' ||
            order.Fulfillment_Status__c == 'Delivered' ||
            order.Fulfillment_Status__c == 'Cancelled') {
            throw auraError('Shipped, delivered, or cancelled orders cannot be cancelled.');
        }

        String correlationId = buildCorrelationId('CANCEL', orderId);
        EventBus.publish(new Order_Fulfillment_Event__e(
            Order_Id__c = String.valueOf(orderId),
            Warehouse_Id__c = order.Assigned_Warehouse__c == null ? null : String.valueOf(order.Assigned_Warehouse__c),
            Action__c = 'CANCEL',
            Correlation_Id__c = correlationId
        ));
        return correlationId;
    }

    private static Order loadOrderForAction(Id orderId) {
        if (orderId == null) {
            throw auraError('Order id is required.');
        }
        List<Order> orders = [
            SELECT Id, OrderNumber, Fulfillment_Status__c, Assigned_Warehouse__c
            FROM Order
            WHERE Id = :orderId
            WITH USER_MODE
        ];
        if (orders.isEmpty()) {
            throw auraError('Order not found or not accessible.');
        }
        return orders[0];
    }

    private static String buildCorrelationId(String action, Id orderId) {
        return action + '-' + String.valueOf(orderId) + '-' + DateTime.now().getTime() +
            '-' + Math.abs(Crypto.getRandomInteger());
    }

    private static AuraHandledException auraError(String message) {
        AuraHandledException auraException = new AuraHandledException(message);
        auraException.setMessage(message);
        return auraException;
    }
}
