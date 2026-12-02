/**
 * Concurrency-safe inventory reservation engine.
 *
 * Reservation strategy
 *  - All candidate inventory lanes for the order's region (plus Global fallback)
 *    are locked with SOQL FOR UPDATE, then sorted in Apex by warehouse priority.
 *    (SOQL does not allow ORDER BY together with FOR UPDATE.)
 *  - An order is reserved atomically against one warehouse that can satisfy every
 *    line item. If no single warehouse can fulfill the order, the order is
 *    backordered and inventory is left untouched.
 *  - All writes are bulkified to one DML statement per object per invocation and
 *    flow through Security.stripInaccessible() + USER_MODE DML.
 */
public with sharing class InventoryReservationService {
    public class ReservationResult {
        @AuraEnabled
        public Id orderId { get; set; }
        @AuraEnabled
        public Boolean success { get; set; }
        @AuraEnabled
        public String message { get; set; }
        @AuraEnabled
        public Id warehouseId { get; set; }

        public ReservationResult() {
        }

        public ReservationResult(Id orderId, Boolean success, String message, Id warehouseId) {
            this.orderId = orderId;
            this.success = success;
            this.message = message;
            this.warehouseId = warehouseId;
        }
    }

    private static final String GLOBAL_REGION = 'Global';
    private static final Integer MAX_REASON_LENGTH = 255;

    @TestVisible
    private static Boolean alertsEnabledOverride;

    /** Convenience wrapper for single-order flows. */
    public static ReservationResult reserveOrder(Id orderId) {
        if (orderId == null) {
            return new ReservationResult(null, false, 'Order id is required.', null);
        }
        List<ReservationResult> results = reserveOrders(new Set<Id>{ orderId });
        if (results.isEmpty()) {
            return new ReservationResult(orderId, false, 'Reservation did not produce a result.', null);
        }
        return results[0];
    }

    /**
     * Reserve a set of orders. Locks all candidate inventory lanes once, then
     * evaluates each order independently. Returns one result per requested order.
     */
    public static List<ReservationResult> reserveOrders(Set<Id> orderIds) {
        List<ReservationResult> results = new List<ReservationResult>();
        if (orderIds == null || orderIds.isEmpty()) {
            return results;
        }

        Map<Id, Order> ordersById = new Map<Id, Order>();
        for (Order order : [
            SELECT Id, OrderNumber, Status, Fulfillment_Status__c, Region__c,
                   Assigned_Warehouse__c, Backorder_Reason__c,
                   (SELECT Id, Product2Id, Product2.Name, Quantity, Reservation_Status__c
                    FROM OrderItems)
            FROM Order
            WHERE Id IN :orderIds
            WITH USER_MODE
        ]) {
            ordersById.put(order.Id, order);
        }

        Set<Id> productIds = new Set<Id>();
        Set<String> regions = new Set<String>();
        for (Id orderId : orderIds) {
            Order order = ordersById.get(orderId);
            if (order == null) {
                results.add(new ReservationResult(null, false, 'Order not found or not accessible.', null));
                continue;
            }
            regions.add(normalizeRegion(order.Region__c));
            for (OrderItem item : order.OrderItems) {
                if (item.Product2Id != null) {
                    productIds.add(item.Product2Id);
                }
            }
        }
        // Global warehouses are always eligible fallback candidates.
        regions.add(GLOBAL_REGION);

        List<Inventory_Item__c> lockedInventory = lockInventory(productIds, regions);
        Map<Id, Map<Id, Inventory_Item__c>> inventoryByWarehouse = groupByWarehouse(lockedInventory);

        Map<Id, Inventory_Item__c> inventoryUpdates = new Map<Id, Inventory_Item__c>();
        List<Order> orderUpdates = new List<Order>();
        Map<Id, OrderItem> orderItemUpdates = new Map<Id, OrderItem>();
        List<Fulfillment_Audit__c> audits = new List<Fulfillment_Audit__c>();
        Map<Id, Low_Stock_Alert__e> lowStockAlerts = new Map<Id, Low_Stock_Alert__e>();

        for (Id orderId : orderIds) {
            Order order = ordersById.get(orderId);
            if (order == null) {
                continue;
            }
            results.add(reserveSingleOrder(
                order,
                inventoryByWarehouse,
                inventoryUpdates,
                orderUpdates,
                orderItemUpdates,
                audits,
                lowStockAlerts
            ));
        }

        if (!inventoryUpdates.isEmpty() || !orderUpdates.isEmpty() || !orderItemUpdates.isEmpty() || !audits.isEmpty()) {
            persistChanges(inventoryUpdates, orderUpdates, orderItemUpdates, audits);
        }

        if (!lowStockAlerts.isEmpty()) {
            EventBus.publish(lowStockAlerts.values());
        }

        return results;
    }

    private static void persistChanges(
        Map<Id, Inventory_Item__c> inventoryUpdates,
        List<Order> orderUpdates,
        Map<Id, OrderItem> orderItemUpdates,
        List<Fulfillment_Audit__c> audits
    ) {
        List<Inventory_Item__c> inventoryPayload = new List<Inventory_Item__c>();
        for (Inventory_Item__c item : inventoryUpdates.values()) {
            inventoryPayload.add(new Inventory_Item__c(
                Id = item.Id,
                Available_Quantity__c = item.Available_Quantity__c,
                Reserved_Quantity__c = item.Reserved_Quantity__c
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

    private static ReservationResult reserveSingleOrder(
        Order order,
        Map<Id, Map<Id, Inventory_Item__c>> inventoryByWarehouse,
        Map<Id, Inventory_Item__c> inventoryUpdates,
        List<Order> orderUpdates,
        Map<Id, OrderItem> orderItemUpdates,
        List<Fulfillment_Audit__c> audits,
        Map<Id, Low_Stock_Alert__e> lowStockAlerts
    ) {
        if (order.Fulfillment_Status__c == 'Reserved') {
            return new ReservationResult(order.Id, true, 'Order is already reserved.', order.Assigned_Warehouse__c);
        }
        if (order.Fulfillment_Status__c == 'Shipped' ||
            order.Fulfillment_Status__c == 'Delivered' ||
            order.Fulfillment_Status__c == 'Cancelled') {
            return new ReservationResult(
                order.Id,
                false,
                'Order is already ' + order.Fulfillment_Status__c + ' and cannot be reserved.',
                order.Assigned_Warehouse__c
            );
        }
        Map<Id, Decimal> requiredByProduct = new Map<Id, Decimal>();
        Map<Id, String> productNames = new Map<Id, String>();
        List<OrderItem> reservableItems = new List<OrderItem>();

        for (OrderItem item : order.OrderItems) {
            if (item.Reservation_Status__c == 'Reserved' || item.Reservation_Status__c == 'Fulfilled') {
                continue;
            }
            Decimal quantity = item.Quantity == null ? 0 : item.Quantity;
            if (item.Product2Id == null || quantity <= 0) {
                continue;
            }
            Decimal current = requiredByProduct.containsKey(item.Product2Id)
                ? requiredByProduct.get(item.Product2Id)
                : 0;
            requiredByProduct.put(item.Product2Id, current + quantity);
            productNames.put(item.Product2Id, item.Product2 == null ? 'Unknown product' : item.Product2.Name);
            reservableItems.add(item);
        }

        if (requiredByProduct.isEmpty()) {
            if (order.OrderItems.isEmpty()) {
                return markBackordered(order, 'Order has no line items to reserve.', orderUpdates, orderItemUpdates, audits);
            }
            return new ReservationResult(order.Id, true, 'No pending quantity to reserve.', order.Assigned_Warehouse__c);
        }

        String region = normalizeRegion(order.Region__c);
        List<WarehouseCandidate> candidates = buildCandidates(inventoryByWarehouse, requiredByProduct, region);

        WarehouseCandidate chosenWarehouse;
        for (WarehouseCandidate candidate : candidates) {
            if (candidate.canFulfill) {
                chosenWarehouse = candidate;
                break;
            }
        }

        if (chosenWarehouse == null) {
            String reason = buildBackorderReason(requiredByProduct, productNames, candidates, region);
            return markBackordered(order, reason, orderUpdates, orderItemUpdates, audits);
        }

        Decimal totalReserved = 0;
        for (Id productId : requiredByProduct.keySet()) {
            Decimal quantity = requiredByProduct.get(productId);
            Inventory_Item__c item = chosenWarehouse.itemsByProduct.get(productId);

            item.Available_Quantity__c = nvl(item.Available_Quantity__c) - quantity;
            item.Reserved_Quantity__c = nvl(item.Reserved_Quantity__c) + quantity;
            inventoryUpdates.put(item.Id, item);
            totalReserved += quantity;

            collectLowStockAlert(item, lowStockAlerts);
        }

        for (OrderItem item : reservableItems) {
            orderItemUpdates.put(item.Id, new OrderItem(Id = item.Id, Reservation_Status__c = 'Reserved'));
        }

        orderUpdates.add(new Order(
            Id = order.Id,
            Fulfillment_Status__c = 'Reserved',
            Assigned_Warehouse__c = chosenWarehouse.warehouseId,
            Backorder_Reason__c = null
        ));

        audits.add(new Fulfillment_Audit__c(
            Order__c = order.Id,
            Warehouse__c = chosenWarehouse.warehouseId,
            Event_Type__c = 'Inventory_Reserved',
            Details__c = 'Reserved ' + formatQuantity(totalReserved) + ' unit(s) for order ' +
                order.OrderNumber + ' at warehouse ' + chosenWarehouse.warehouseCode +
                ' (' + chosenWarehouse.region + ' region).'
        ));

        return new ReservationResult(
            order.Id,
            true,
            'Reserved ' + formatQuantity(totalReserved) + ' unit(s) at ' + chosenWarehouse.warehouseCode + '.',
            chosenWarehouse.warehouseId
        );
    }

    private static ReservationResult markBackordered(
        Order order,
        String reason,
        List<Order> orderUpdates,
        Map<Id, OrderItem> orderItemUpdates,
        List<Fulfillment_Audit__c> audits
    ) {
        String safeReason = FulfillmentSecurity.truncate(reason, MAX_REASON_LENGTH);
        Boolean wasBackordered = order.Fulfillment_Status__c == 'Backordered';

        orderUpdates.add(new Order(
            Id = order.Id,
            Fulfillment_Status__c = 'Backordered',
            Assigned_Warehouse__c = null,
            Backorder_Reason__c = safeReason
        ));

        for (OrderItem item : order.OrderItems) {
            if (item.Reservation_Status__c == 'Reserved' || item.Reservation_Status__c == 'Fulfilled') {
                continue;
            }
            orderItemUpdates.put(item.Id, new OrderItem(Id = item.Id, Reservation_Status__c = 'Backordered'));
        }

        if (!wasBackordered) {
            audits.add(new Fulfillment_Audit__c(
                Order__c = order.Id,
                Event_Type__c = 'Backorder_Created',
                Details__c = 'Order ' + order.OrderNumber + ' entered backorder. ' + safeReason
            ));
        }

        return new ReservationResult(order.Id, false, safeReason, null);
    }

    private static List<Inventory_Item__c> lockInventory(Set<Id> productIds, Set<String> regions) {
        if (productIds.isEmpty()) {
            return new List<Inventory_Item__c>();
        }

        Map<String, Object> binds = new Map<String, Object>{
            'productIds' => productIds,
            'regions' => regions
        };

        // FOR UPDATE cannot be combined with ORDER BY; sorting happens in Apex.
        String soql =
            'SELECT Id, Name, Warehouse__c, Warehouse__r.Name, Warehouse__r.Code__c, ' +
            'Warehouse__r.Priority__c, Warehouse__r.Region__c, Product__c, Product__r.Name, ' +
            'Available_Quantity__c, Reserved_Quantity__c, Reorder_Threshold__c ' +
            'FROM Inventory_Item__c ' +
            'WHERE Product__c IN :productIds ' +
            'AND Warehouse__r.Is_Active__c = true ' +
            'AND Warehouse__r.Region__c IN :regions ' +
            'FOR UPDATE';

        return Database.queryWithBinds(soql, binds, AccessLevel.USER_MODE);
    }

    private static Map<Id, Map<Id, Inventory_Item__c>> groupByWarehouse(List<Inventory_Item__c> inventory) {
        Map<Id, Map<Id, Inventory_Item__c>> grouped = new Map<Id, Map<Id, Inventory_Item__c>>();
        for (Inventory_Item__c item : inventory) {
            if (item.Warehouse__c == null || item.Warehouse__r == null) {
                continue;
            }
            if (!grouped.containsKey(item.Warehouse__c)) {
                grouped.put(item.Warehouse__c, new Map<Id, Inventory_Item__c>());
            }
            grouped.get(item.Warehouse__c).put(item.Product__c, item);
        }
        return grouped;
    }

    private static List<WarehouseCandidate> buildCandidates(
        Map<Id, Map<Id, Inventory_Item__c>> inventoryByWarehouse,
        Map<Id, Decimal> requiredByProduct,
        String orderRegion
    ) {
        List<WarehouseCandidate> candidates = new List<WarehouseCandidate>();

        for (Id warehouseId : inventoryByWarehouse.keySet()) {
            Map<Id, Inventory_Item__c> itemsByProduct = inventoryByWarehouse.get(warehouseId);
            if (itemsByProduct.isEmpty()) {
                continue;
            }

            Inventory_Item__c sample = itemsByProduct.values()[0];
            String warehouseRegion = sample.Warehouse__r.Region__c;
            if (warehouseRegion != orderRegion && warehouseRegion != GLOBAL_REGION) {
                continue;
            }

            WarehouseCandidate candidate = new WarehouseCandidate();
            candidate.warehouseId = warehouseId;
            candidate.warehouseCode = sample.Warehouse__r.Code__c;
            candidate.warehouseName = sample.Warehouse__r.Name;
            candidate.region = warehouseRegion;
            candidate.priority = sample.Warehouse__r.Priority__c;
            candidate.canFulfill = true;

            for (Id productId : requiredByProduct.keySet()) {
                Inventory_Item__c item = itemsByProduct.get(productId);
                if (item == null) {
                    candidate.canFulfill = false;
                } else {
                    candidate.itemsByProduct.put(productId, item);
                    if (nvl(item.Available_Quantity__c) < requiredByProduct.get(productId)) {
                        candidate.canFulfill = false;
                    }
                }
            }

            candidates.add(candidate);
        }

        candidates.sort(new CandidateComparator(orderRegion));
        return candidates;
    }

    private static String buildBackorderReason(
        Map<Id, Decimal> requiredByProduct,
        Map<Id, String> productNames,
        List<WarehouseCandidate> candidates,
        String region
    ) {
        Map<Id, Decimal> totalAvailable = new Map<Id, Decimal>();
        for (WarehouseCandidate candidate : candidates) {
            for (Id productId : requiredByProduct.keySet()) {
                Inventory_Item__c item = candidate.itemsByProduct.get(productId);
                if (item != null) {
                    Decimal existing = totalAvailable.containsKey(productId) ? totalAvailable.get(productId) : 0;
                    totalAvailable.put(productId, existing + nvl(item.Available_Quantity__c));
                    if (String.isNotBlank(item.Product__r == null ? null : item.Product__r.Name)) {
                        productNames.put(productId, item.Product__r.Name);
                    }
                }
            }
        }

        List<String> shortages = new List<String>();
        for (Id productId : requiredByProduct.keySet()) {
            Decimal available = totalAvailable.containsKey(productId) ? totalAvailable.get(productId) : 0;
            Decimal needed = requiredByProduct.get(productId);
            if (available < needed) {
                String name = productNames.containsKey(productId) ? productNames.get(productId) : 'Product';
                shortages.add(name + ' (need ' + formatQuantity(needed) + ', available ' + formatQuantity(available) + ')');
            }
        }

        String reason;
        if (!shortages.isEmpty()) {
            reason = 'Insufficient stock in ' + region + ' region (Global fallback included): ' +
                String.join(shortages, '; ') + '.';
        } else {
            reason = 'No single eligible warehouse in ' + region +
                ' region (Global fallback included) can fulfill all line items without splitting inventory.';
        }
        return FulfillmentSecurity.truncate(reason, MAX_REASON_LENGTH);
    }

    private static void collectLowStockAlert(
        Inventory_Item__c item,
        Map<Id, Low_Stock_Alert__e> lowStockAlerts
    ) {
        if (!alertsEnabled()) {
            return;
        }
        if (nvl(item.Available_Quantity__c) > nvl(item.Reorder_Threshold__c)) {
            return;
        }
        lowStockAlerts.put(item.Id, new Low_Stock_Alert__e(
            Inventory_Item_Id__c = String.valueOf(item.Id),
            Warehouse_Code__c = item.Warehouse__r == null ? null : item.Warehouse__r.Code__c,
            Product_Name__c = item.Product__r == null ? null : item.Product__r.Name,
            Remaining_Qty__c = item.Available_Quantity__c
        ));
    }

    private static Boolean alertsEnabled() {
        if (alertsEnabledOverride != null) {
            return alertsEnabledOverride;
        }
        Fulfillment_Setting__mdt setting;
        try {
            setting = Fulfillment_Setting__mdt.getInstance('Default');
        } catch (Exception ex) {
            return true;
        }
        if (setting == null) {
            return true;
        }
        return setting.Low_Stock_Alerts_Enabled__c == null || setting.Low_Stock_Alerts_Enabled__c;
    }

    private static String normalizeRegion(String region) {
        return String.isBlank(region) ? GLOBAL_REGION : region;
    }

    private static Decimal nvl(Decimal value) {
        return value == null ? 0 : value;
    }

    private static String formatQuantity(Decimal value) {
        Decimal safeValue = nvl(value);
        return safeValue.stripTrailingZeros().toPlainString();
    }

    private class WarehouseCandidate {
        public Id warehouseId;
        public String warehouseCode;
        public String warehouseName;
        public String region;
        public Decimal priority;
        public Boolean canFulfill = true;
        public Map<Id, Inventory_Item__c> itemsByProduct = new Map<Id, Inventory_Item__c>();
    }

    private class CandidateComparator implements Comparator<WarehouseCandidate> {
        private final String orderRegion;

        public CandidateComparator(String orderRegion) {
            this.orderRegion = orderRegion;
        }

        public Integer compare(WarehouseCandidate left, WarehouseCandidate right) {
            Integer leftRank = left.region == orderRegion ? 0 : 1;
            Integer rightRank = right.region == orderRegion ? 0 : 1;
            if (leftRank != rightRank) {
                return leftRank - rightRank;
            }

            Decimal leftPriority = left.priority == null ? 999999 : left.priority;
            Decimal rightPriority = right.priority == null ? 999999 : right.priority;
            if (leftPriority != rightPriority) {
                return leftPriority < rightPriority ? -1 : 1;
            }

            String leftName = left.warehouseName == null ? '' : left.warehouseName;
            String rightName = right.warehouseName == null ? '' : right.warehouseName;
            return leftName.compareTo(rightName);
        }
    }
}
