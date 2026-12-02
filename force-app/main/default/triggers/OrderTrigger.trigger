trigger OrderTrigger on Order (after update) {
    new OrderTriggerHandler().run();
}
