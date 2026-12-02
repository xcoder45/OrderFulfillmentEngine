public with sharing class OrderFulfillmentEventTriggerHandler extends FulfillmentTriggerHandler {
    public override String getName() {
        return 'OrderFulfillmentEventTriggerHandler';
    }

    public override void afterInsert() {
        List<Order_Fulfillment_Event__e> events = new List<Order_Fulfillment_Event__e>();
        for (SObject record : Trigger.new) {
            events.add((Order_Fulfillment_Event__e) record);
        }
        OrderFulfillmentEventHandler.handle(events);
    }
}
