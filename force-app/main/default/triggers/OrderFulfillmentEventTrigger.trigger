trigger OrderFulfillmentEventTrigger on Order_Fulfillment_Event__e (after insert) {
    new OrderFulfillmentEventTriggerHandler().run();
}
