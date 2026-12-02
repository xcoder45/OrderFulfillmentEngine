/**
 * Shared test fixtures for the fulfillment engine.
 *
 * All helpers use plain DML because tests execute as a system administrator.
 * The factory is deliberately free of assertions so individual test classes can
 * express their own intent.
 */
@IsTest
public class FulfillmentTestDataFactory {
    private static Pricebook2 cachedPricebook;
    private static Integer sequence = 0;

    public class Scenario {
        public Account account;
        public Product2 product;
        public PricebookEntry pricebookEntry;
        public Warehouse__c warehouse;
        public Inventory_Item__c inventory;
        public Order order;
        public OrderItem orderItem;
    }

    public static Integer nextSequence() {
        sequence++;
        return sequence;
    }

    public static Account createAccount() {
        Account account = new Account(Name = 'Fulfillment Test Account ' + nextSequence());
        insert account;
        return account;
    }

    public static Pricebook2 getPricebook() {
        if (cachedPricebook != null) {
            return cachedPricebook;
        }
        List<Pricebook2> activePricebooks = [
            SELECT Id
            FROM Pricebook2
            WHERE IsActive = true
            LIMIT 1
        ];
        if (!activePricebooks.isEmpty()) {
            cachedPricebook = activePricebooks[0];
            return cachedPricebook;
        }
        Pricebook2 pricebook = new Pricebook2(
            Name = 'Fulfillment Test Pricebook ' + DateTime.now().getTime(),
            IsActive = true
        );
        insert pricebook;
        cachedPricebook = pricebook;
        return cachedPricebook;
    }

    public static Product2 createProduct() {
        Integer suffix = nextSequence();
        Product2 product = new Product2(
            Name = 'Fulfillment Test Product ' + suffix,
            StockKeepingUnit = 'FUL-SKU-' + suffix,
            IsActive = true
        );
        insert product;
        return product;
    }

    public static PricebookEntry createPricebookEntry(Id productId) {
        Pricebook2 pricebook = getPricebook();
        Id standardPricebookId = Test.getStandardPricebookId();

        // Every product needs a standard price before it can be priced in a
        // custom pricebook, even when the standard pricebook is inactive.
        List<PricebookEntry> standardEntries = [
            SELECT Id
            FROM PricebookEntry
            WHERE Pricebook2Id = :standardPricebookId
            AND Product2Id = :productId
            LIMIT 1
        ];
        PricebookEntry standardEntry;
        if (standardEntries.isEmpty()) {
            standardEntry = new PricebookEntry(
                Pricebook2Id = standardPricebookId,
                Product2Id = productId,
                UnitPrice = 25,
                IsActive = true
            );
            insert standardEntry;
        } else {
            standardEntry = standardEntries[0];
        }

        if (pricebook.Id == standardPricebookId) {
            return standardEntry;
        }

        List<PricebookEntry> existing = [
            SELECT Id
            FROM PricebookEntry
            WHERE Pricebook2Id = :pricebook.Id
            AND Product2Id = :productId
            LIMIT 1
        ];
        if (!existing.isEmpty()) {
            return existing[0];
        }
        PricebookEntry entry = new PricebookEntry(
            Pricebook2Id = pricebook.Id,
            Product2Id = productId,
            UnitPrice = 25,
            IsActive = true
        );
        insert entry;
        return entry;
    }

    public static Warehouse__c createWarehouse(String region, Decimal priority) {
        return createWarehouse('WH' + nextSequence(), region, priority, true);
    }

    public static Warehouse__c createWarehouse(String code, String region, Decimal priority, Boolean active) {
        Warehouse__c warehouse = new Warehouse__c(
            Name = 'Warehouse ' + code,
            Code__c = code,
            Region__c = region,
            Priority__c = priority,
            Is_Active__c = active
        );
        insert warehouse;
        return warehouse;
    }

    public static Inventory_Item__c createInventory(
        Id warehouseId,
        Id productId,
        Decimal available,
        Decimal threshold
    ) {
        return createInventory(warehouseId, productId, available, 0, threshold);
    }

    public static Inventory_Item__c createInventory(
        Id warehouseId,
        Id productId,
        Decimal available,
        Decimal reserved,
        Decimal threshold
    ) {
        Inventory_Item__c item = new Inventory_Item__c(
            Warehouse__c = warehouseId,
            Product__c = productId,
            Available_Quantity__c = available,
            Reserved_Quantity__c = reserved,
            Reorder_Threshold__c = threshold,
            Composite_Key__c = String.valueOf(warehouseId) + '|' + String.valueOf(productId)
        );
        insert item;
        return item;
    }

    public static Order createOrder(String region, String fulfillmentStatus) {
        Account account = createAccount();
        return createOrder(account.Id, getPricebook().Id, region, fulfillmentStatus);
    }

    public static Order createOrder(
        Id accountId,
        Id pricebookId,
        String region,
        String fulfillmentStatus
    ) {
        Order order = new Order(
            AccountId = accountId,
            Pricebook2Id = pricebookId,
            EffectiveDate = Date.today(),
            Status = 'Draft',
            Region__c = region,
            Fulfillment_Status__c = fulfillmentStatus
        );
        insert order;
        return order;
    }

    public static OrderItem createOrderItem(
        Id orderId,
        Id productId,
        Id pricebookEntryId,
        Decimal quantity,
        String reservationStatus
    ) {
        OrderItem item = new OrderItem(
            OrderId = orderId,
            Product2Id = productId,
            PricebookEntryId = pricebookEntryId,
            Quantity = quantity,
            UnitPrice = 25,
            Reservation_Status__c = reservationStatus
        );
        insert item;
        return item;
    }

    /**
     * One account, one product, one warehouse and one order with a single line.
     * Pass a null fulfillment status when the test needs the update transition
     * to fire OrderTrigger.
     */
    public static Scenario buildScenario(
        String region,
        Decimal quantity,
        Decimal available,
        String fulfillmentStatus
    ) {
        return buildScenario(region, quantity, available, 3, fulfillmentStatus);
    }

    public static Scenario buildScenario(
        String region,
        Decimal quantity,
        Decimal available,
        Decimal threshold,
        String fulfillmentStatus
    ) {
        Scenario scenario = new Scenario();
        scenario.account = createAccount();
        scenario.product = createProduct();
        scenario.pricebookEntry = createPricebookEntry(scenario.product.Id);
        scenario.warehouse = createWarehouse(region, 1);
        scenario.inventory = createInventory(
            scenario.warehouse.Id,
            scenario.product.Id,
            available,
            threshold
        );
        scenario.order = createOrder(
            scenario.account.Id,
            getPricebook().Id,
            region,
            fulfillmentStatus
        );
        scenario.orderItem = createOrderItem(
            scenario.order.Id,
            scenario.product.Id,
            scenario.pricebookEntry.Id,
            quantity,
            'Pending'
        );
        return scenario;
    }

    public static Order reloadOrder(Id orderId) {
        return [
            SELECT Id, OrderNumber, Status, Fulfillment_Status__c, Region__c,
                   Assigned_Warehouse__c, Backorder_Reason__c
            FROM Order
            WHERE Id = :orderId
        ];
    }

    public static OrderItem reloadOrderItem(Id orderItemId) {
        return [
            SELECT Id, Product2Id, Quantity, Reservation_Status__c
            FROM OrderItem
            WHERE Id = :orderItemId
        ];
    }

    public static Inventory_Item__c reloadInventory(Id inventoryId) {
        return [
            SELECT Id, Available_Quantity__c, Reserved_Quantity__c
            FROM Inventory_Item__c
            WHERE Id = :inventoryId
        ];
    }
}
