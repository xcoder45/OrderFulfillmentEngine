@IsTest
private class OrderItemTriggerHandlerTest {
    @IsTest
    static void blankReservationStatusDefaultsToPending() {
        Order order = FulfillmentTestDataFactory.createOrder('North', 'Pending');
        Product2 product = FulfillmentTestDataFactory.createProduct();
        PricebookEntry entry = FulfillmentTestDataFactory.createPricebookEntry(product.Id);

        Test.startTest();
        OrderItem item = FulfillmentTestDataFactory.createOrderItem(
            order.Id,
            product.Id,
            entry.Id,
            2,
            null
        );
        Test.stopTest();

        System.assertEquals(
            'Pending',
            FulfillmentTestDataFactory.reloadOrderItem(item.Id).Reservation_Status__c
        );
    }

    @IsTest
    static void explicitReservationStatusIsPreserved() {
        Order order = FulfillmentTestDataFactory.createOrder('North', 'Reserved');
        Product2 product = FulfillmentTestDataFactory.createProduct();
        PricebookEntry entry = FulfillmentTestDataFactory.createPricebookEntry(product.Id);

        OrderItem item = FulfillmentTestDataFactory.createOrderItem(
            order.Id,
            product.Id,
            entry.Id,
            3,
            'Reserved'
        );

        System.assertEquals('Reserved', item.Reservation_Status__c);
    }
}
