/**
 * Event-driven fulfilment lifecycle subscriber.
 *
 * RESERVE -> delegates to InventoryReservationService (row-locked).
 * SHIP    -> permanently consumes reserved stock, fulfils lines, marks order Shipped.
 * CANCEL  -> releases reserved stock back to available, marks order Cancelled.
 *
 * Every state transition writes an immutable Fulfillment_Audit__c record.
 */
public with sharing class OrderFulfillmentEventHandler {
    private static final String ACTION_RESERVE = 'RESERVE';
    private static final String ACTION_SHIP = 'SHIP';
    private static final String ACTION_CANCEL = 'CANCEL';

    public static void handle(List<Order_Fulfillment_Event__e> events) {
        if (events == null || events.isEmpty()) {
            return;
        }

        Set<Id> reserveOrderIds = new Set<Id>();
        Map<Id, String> shipCorrelations = new Map<Id, String>();
        Map<Id, String> cancelCorrelations = new Map<Id, String>();

        for (Order_Fulfillment_Event__e event : events) {
            Id orderId = FulfillmentSecurity.parseId(event.Order_Id__c);
            if (orderId == null) {
                System.debug(LoggingLevel.WARN, 'Ignoring fulfillment event with invalid order id: ' + event.Order_Id__c);
                continue;
            }

            String action = event.Action__c == null ? '' : event.Action__c.toUpperCase();
            if (action == ACTION_RESERVE) {
                reserveOrderIds.add(orderId);
            } else if (action == ACTION_SHIP) {
                shipCorrelations.put(orderId, event.Correlation_Id__c);
            } else if (action == ACTION_CANCEL) {
                cancelCorrelations.put(orderId, event.Correlation_Id__c);
            } else {
                System.debug(LoggingLevel.WARN, 'Ignoring fulfillment event with unsupported action: ' + event.Action__c);
            }
        }

        // Cancellation wins over a simultaneous shipment request for the same order.
        for (Id cancelledOrderId : cancelCorrelations.keySet()) {
            shipCorrelations.remove(cancelledOrderId);
        }

        if (!reserveOrderIds.isEmpty()) {
            InventoryReservationService.reserveOrders(reserveOrderIds);
        }
        if (!shipCorrelations.isEmpty()) {
            shipOrders(shipCorrelations);
        }
        if (!cancelCorrelations.isEmpty()) {
            cancelOrders(cancelCorrelations);
        }
    }

    private static void shipOrders(Map<Id, String> orderCorrelations) {
        Map<Id, Order> ordersById = loadOrders(orderCorrelations.keySet());
        if (ordersById.isEmpty()) {
            return;
        }

        Map<Id, List<OrderItem>> itemsByOrder = loadOrderItems(ordersById.keySet());
        Map<String, Inventory_Item__c> inventoryByKey = lockInventoryForOrders(ordersById, itemsByOrder);

        Map<Id, Inventory_Item__c> inventoryUpdates = new Map<Id, Inventory_Item__c>();
        List<Order> orderUpdates = new List<Order>();
        Map<Id, OrderItem> orderItemUpdates = new Map<Id, OrderItem>();
        List<Fulfillment_Audit__c> audits = new List<Fulfillment_Audit__c>();

        for (Id orderId : orderCorrelations.keySet()) {
            Order order = ordersById.get(orderId);
            if (order == null) {
                System.debug(LoggingLevel.WARN, 'SHIP event references inaccessible order ' + orderId);
                continue;
            }
            if (order.Fulfillment_Status__c != 'Reserved' && order.Fulfillment_Status__c != 'Picking') {
                System.debug(LoggingLevel.WARN, 'Skipping SHIP for order ' + order.OrderNumber + ' in status ' + order.Fulfillment_Status__c);
                continue;
            }
            if (order.Assigned_Warehouse__c == null) {
                System.debug(LoggingLevel.WARN, 'Skipping SHIP for order ' + order.OrderNumber + ': no assigned warehouse.');
                continue;
            }

            List<OrderItem> items = itemsByOrder.containsKey(orderId)
                ? itemsByOrder.get(orderId)
                : new List<OrderItem>();

            Map<Id, Decimal> shippedByProduct = new Map<Id, Decimal>();
            for (OrderItem item : items) {
                if (item.Reservation_Status__c == 'Fulfilled' || item.Product2Id == null) {
                    continue;
                }
                Decimal quantity = nvl(item.Quantity);
                if (quantity <= 0) {
                    continue;
                }
                Decimal existing = shippedByProduct.containsKey(item.Product2Id)
                    ? shippedByProduct.get(item.Product2Id)
                    : 0;
                shippedByProduct.put(item.Product2Id, existing + quantity);
            }

            for (Id productId : shippedByProduct.keySet()) {
                Inventory_Item__c inventory = inventoryByKey.get(
                    inventoryKey(order.Assigned_Warehouse__c, productId)
                );
                if (inventory == null) {
                    continue;
                }
                Decimal remaining = nvl(inventory.Reserved_Quantity__c) - shippedByProduct.get(productId);
                inventory.Reserved_Quantity__c = remaining < 0 ? 0 : remaining;
                inventoryUpdates.put(inventory.Id, inventory);
            }

            for (OrderItem item : items) {
                if (item.Reservation_Status__c == 'Fulfilled') {
                    continue;
                }
                orderItemUpdates.put(item.Id, new OrderItem(Id = item.Id, Reservation_Status__c = 'Fulfilled'));
            }

            orderUpdates.add(new Order(Id = order.Id, Fulfillment_Status__c = 'Shipped'));
            audits.add(new Fulfillment_Audit__c(
                Order__c = order.Id,
                Warehouse__c = order.Assigned_Warehouse__c,
                Event_Type__c = 'Shipped',
                Details__c = 'Order ' + order.OrderNumber + ' shipped from warehouse ' +
                    (order.Assigned_Warehouse__r == null ? 'unknown' : order.Assigned_Warehouse__r.Code__c) +
                    '. Correlation: ' + correlationValue(orderCorrelations.get(orderId)) + '.'
            ));
        }

        persist(
            inventoryUpdates,
            orderUpdates,
            orderItemUpdates,
            audits
        );
    }

    private static void cancelOrders(Map<Id, String> orderCorrelations) {
        Map<Id, Order> ordersById = loadOrders(orderCorrelations.keySet());
        if (ordersById.isEmpty()) {
            return;
        }

        Map<Id, List<OrderItem>> itemsByOrder = loadOrderItems(ordersById.keySet());
        Map<String, Inventory_Item__c> inventoryByKey = lockInventoryForOrders(ordersById, itemsByOrder);

        Map<Id, Inventory_Item__c> inventoryUpdates = new Map<Id, Inventory_Item__c>();
        List<Order> orderUpdates = new List<Order>();
        Map<Id, OrderItem> orderItemUpdates = new Map<Id, OrderItem>();
        List<Fulfillment_Audit__c> audits = new List<Fulfillment_Audit__c>();

        for (Id orderId : orderCorrelations.keySet()) {
            Order order = ordersById.get(orderId);
            if (order == null) {
                System.debug(LoggingLevel.WARN, 'CANCEL event references inaccessible order ' + orderId);
                continue;
            }
            if (order.Fulfillment_Status__c == 'Shipped' ||
                order.Fulfillment_Status__c == 'Delivered' ||
                order.Fulfillment_Status__c == 'Cancelled') {
                System.debug(LoggingLevel.WARN, 'Skipping CANCEL for order ' + order.OrderNumber + ' in status ' + order.Fulfillment_Status__c);
                continue;
            }

            List<OrderItem> items = itemsByOrder.containsKey(orderId)
                ? itemsByOrder.get(orderId)
                : new List<OrderItem>();

            Map<Id, Decimal> releasedByProduct = new Map<Id, Decimal>();
            for (OrderItem item : items) {
                if (item.Reservation_Status__c != 'Reserved' || item.Product2Id == null) {
                    continue;
                }
                Decimal quantity = nvl(item.Quantity);
                if (quantity <= 0) {
                    continue;
                }
                Decimal existing = releasedByProduct.containsKey(item.Product2Id)
                    ? releasedByProduct.get(item.Product2Id)
                    : 0;
                releasedByProduct.put(item.Product2Id, existing + quantity);
            }

            Decimal totalReleased = 0;
            if (order.Assigned_Warehouse__c != null) {
                for (Id productId : releasedByProduct.keySet()) {
                    Inventory_Item__c inventory = inventoryByKey.get(
                        inventoryKey(order.Assigned_Warehouse__c, productId)
                    );
                    if (inventory == null) {
                        continue;
                    }
                    Decimal quantity = releasedByProduct.get(productId);
                    inventory.Available_Quantity__c = nvl(inventory.Available_Quantity__c) + quantity;
                    Decimal remainingReserved = nvl(inventory.Reserved_Quantity__c) - quantity;
                    inventory.Reserved_Quantity__c = remainingReserved < 0 ? 0 : remainingReserved;
                    inventoryUpdates.put(inventory.Id, inventory);
                    totalReleased += quantity;
                }
            }

            for (OrderItem item : items) {
                if (item.Reservation_Status__c == 'Fulfilled') {
                    continue;
                }
                orderItemUpdates.put(item.Id, new OrderItem(Id = item.Id, Reservation_Status__c = 'Pending'));
            }

            orderUpdates.add(new Order(
                Id = order.Id,
                Fulfillment_Status__c = 'Cancelled',
                Assigned_Warehouse__c = null,
                Backorder_Reason__c = null
            ));

            audits.add(new Fulfillment_Audit__c(
                Order__c = order.Id,
                Warehouse__c = order.Assigned_Warehouse__c,
                Event_Type__c = 'Released',
                Details__c = 'Order ' + order.OrderNumber + ' cancelled. Released ' +
                    totalReleased.stripTrailingZeros().toPlainString() + ' reserved unit(s) back to available stock. Correlation: ' +
                    correlationValue(orderCorrelations.get(orderId)) + '.'
            ));
        }

        persist(
            inventoryUpdates,
            orderUpdates,
            orderItemUpdates,
            audits
        );
    }

    private static void persist(
        Map<Id, Inventory_Item__c> inventoryUpdates,
        List<Order> orderUpdates,
        Map<Id, OrderItem> orderItemUpdates,
        List<Fulfillment_Audit__c> audits
    ) {
        if (inventoryUpdates.isEmpty() && orderUpdates.isEmpty() && orderItemUpdates.isEmpty() && audits.isEmpty()) {
            return;
        }

        List<Inventory_Item__c> inventoryPayload = new List<Inventory_Item__c>();
        for (Inventory_Item__c inventory : inventoryUpdates.values()) {
            inventoryPayload.add(new Inventory_Item__c(
                Id = inventory.Id,
                Available_Quantity__c = inventory.Available_Quantity__c,
                Reserved_Quantity__c = inventory.Reserved_Quantity__c
            ));
        }

        Boolean wasBypassed = FulfillmentTriggerHandler.isBypassed('OrderTriggerHandler');
        FulfillmentTriggerHandler.bypass('OrderTriggerHandler');
        try {
            FulfillmentSecurity.updateAsUser(inventoryPayload);
            FulfillmentSecurity.updateAsUser(orderUpdates);
            if (!orderItemUpdates.isEmpty()) {
                FulfillmentSecurity.updateAsUser(new List<OrderItem>(orderItemUpdates.values()));
            }
            FulfillmentAuditService.logAll(audits);
        } finally {
            if (!wasBypassed) {
                FulfillmentTriggerHandler.clearBypass('OrderTriggerHandler');
            }
        }
    }

    private static Map<Id, Order> loadOrders(Set<Id> orderIds) {
        Map<Id, Order> ordersById = new Map<Id, Order>();
        for (Order order : [
            SELECT Id, OrderNumber, Fulfillment_Status__c, Assigned_Warehouse__c,
                   Assigned_Warehouse__r.Code__c
            FROM Order
            WHERE Id IN :orderIds
            WITH USER_MODE
        ]) {
            ordersById.put(order.Id, order);
        }
        return ordersById;
    }

    private static Map<Id, List<OrderItem>> loadOrderItems(Set<Id> orderIds) {
        Map<Id, List<OrderItem>> itemsByOrder = new Map<Id, List<OrderItem>>();
        for (OrderItem item : [
            SELECT Id, OrderId, Product2Id, Quantity, Reservation_Status__c
            FROM OrderItem
            WHERE OrderId IN :orderIds
            WITH USER_MODE
        ]) {
            if (!itemsByOrder.containsKey(item.OrderId)) {
                itemsByOrder.put(item.OrderId, new List<OrderItem>());
            }
            itemsByOrder.get(item.OrderId).add(item);
        }
        return itemsByOrder;
    }

    private static Map<String, Inventory_Item__c> lockInventoryForOrders(
        Map<Id, Order> ordersById,
        Map<Id, List<OrderItem>> itemsByOrder
    ) {
        Set<Id> warehouseIds = new Set<Id>();
        Set<Id> productIds = new Set<Id>();

        for (Order order : ordersById.values()) {
            if (order.Assigned_Warehouse__c != null) {
                warehouseIds.add(order.Assigned_Warehouse__c);
            }
        }
        for (List<OrderItem> items : itemsByOrder.values()) {
            for (OrderItem item : items) {
                if (item.Product2Id != null) {
                    productIds.add(item.Product2Id);
                }
            }
        }

        Map<String, Inventory_Item__c> inventoryByKey = new Map<String, Inventory_Item__c>();
        if (warehouseIds.isEmpty() || productIds.isEmpty()) {
            return inventoryByKey;
        }

        Map<String, Object> binds = new Map<String, Object>{
            'warehouseIds' => warehouseIds,
            'productIds' => productIds
        };
        String soql =
            'SELECT Id, Warehouse__c, Product__c, Available_Quantity__c, Reserved_Quantity__c ' +
            'FROM Inventory_Item__c ' +
            'WHERE Warehouse__c IN :warehouseIds AND Product__c IN :productIds ' +
            'FOR UPDATE';

        for (SObject record : Database.queryWithBinds(soql, binds, AccessLevel.USER_MODE)) {
            Inventory_Item__c inventory = (Inventory_Item__c) record;
            inventoryByKey.put(inventoryKey(inventory.Warehouse__c, inventory.Product__c), inventory);
        }
        return inventoryByKey;
    }

    private static String inventoryKey(Id warehouseId, Id productId) {
        return String.valueOf(warehouseId) + '|' + String.valueOf(productId);
    }

    private static String correlationValue(String correlationId) {
        return String.isBlank(correlationId) ? 'n/a' : correlationId;
    }

    private static Decimal nvl(Decimal value) {
        return value == null ? 0 : value;
    }
}
