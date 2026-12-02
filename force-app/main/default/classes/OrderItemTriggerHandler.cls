public with sharing class OrderItemTriggerHandler extends FulfillmentTriggerHandler {
    public override String getName() {
        return 'OrderItemTriggerHandler';
    }

    public override void beforeInsert() {
        for (SObject record : Trigger.new) {
            OrderItem item = (OrderItem) record;
            if (String.isBlank(item.Reservation_Status__c)) {
                item.Reservation_Status__c = 'Pending';
            }
        }
    }
}
