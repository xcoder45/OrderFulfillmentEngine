/**
 * Periodic re-evaluation of backordered orders. Inventory is re-queried with
 * FOR UPDATE inside execute() (supported for batch execute contexts) so a
 * restock can be safely allocated without overselling.
 */
public with sharing class BackorderReallocationBatch implements Database.Batchable<SObject> {
    public Database.QueryLocator start(Database.BatchableContext context) {
        // Only orders still sitting in Backordered are candidates. Cancelled and
        // shipped orders have already moved to a terminal fulfillment status.
        Map<String, Object> binds = new Map<String, Object>{
            'backordered' => 'Backordered'
        };
        return Database.getQueryLocatorWithBinds(
            'SELECT Id FROM Order WHERE Fulfillment_Status__c = :backordered',
            binds,
            AccessLevel.USER_MODE
        );
    }

    public void execute(Database.BatchableContext context, List<Order> scope) {
        Set<Id> orderIds = new Set<Id>();
        for (Order order : scope) {
            orderIds.add(order.Id);
        }
        if (orderIds.isEmpty()) {
            return;
        }

        try {
            List<InventoryReservationService.ReservationResult> results =
                InventoryReservationService.reserveOrders(orderIds);
            Integer successCount = 0;
            for (InventoryReservationService.ReservationResult result : results) {
                if (result.success) {
                    successCount++;
                }
            }
            System.debug(
                LoggingLevel.INFO,
                'BackorderReallocationBatch processed ' + orderIds.size() +
                ' order(s); reallocated ' + successCount + '.'
            );
        } catch (Exception ex) {
            System.debug(
                LoggingLevel.ERROR,
                'Backorder reallocation failed for batch chunk: ' + ex.getMessage()
            );
        }
    }

    public void finish(Database.BatchableContext context) {
        System.debug(LoggingLevel.INFO, 'BackorderReallocationBatch finished.');
    }
}
