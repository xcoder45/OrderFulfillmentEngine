trigger LowStockAlertTrigger on Low_Stock_Alert__e (after insert) {
    new LowStockAlertTriggerHandler().run();
}
