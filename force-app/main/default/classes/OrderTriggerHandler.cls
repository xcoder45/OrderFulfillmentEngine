public with sharing class OrderTriggerHandler extends FulfillmentTriggerHandler {
    public override String getName() {
        return 'OrderTriggerHandler';
    }

    public override void afterUpdate() {
        Set<Id> ordersToReserve = new Set<Id>();

        for (SObject record : Trigger.new) {
            Order newOrder = (Order) record;
            Order oldOrder = (Order) Trigger.oldMap.get(newOrder.Id);

            Boolean becamePending =
                newOrder.Fulfillment_Status__c == 'Pending' &&
                oldOrder.Fulfillment_Status__c != 'Pending';

            Boolean becameActivated =
                newOrder.Status == 'Activated' &&
                oldOrder.Status != 'Activated';

            if (becamePending || becameActivated) {
                ordersToReserve.add(newOrder.Id);
            }
        }

        if (!ordersToReserve.isEmpty()) {
            InventoryReservationService.reserveOrders(ordersToReserve);
        }
    }
}
