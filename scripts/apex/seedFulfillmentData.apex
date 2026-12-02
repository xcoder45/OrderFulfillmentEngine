/**
 * Idempotent demo data seed for the Event-Driven Order & Inventory Engine.
 *
 * Run with:
 *   sf apex run --file scripts/apex/seedFulfillmentData.apex --target-org SyncDevOrg
 *
 * What it creates (only when missing, so re-running is safe):
 *   - 3 warehouses: North, South and a Global fallback
 *   - 4 products with Standard + active pricebook entries
 *   - 12 inventory lanes (4 products x 3 warehouses)
 *   - 10 orders: 6 that reserve cleanly and 4 engineered to backorder
 *   - the hourly BackorderReallocationScheduler job
 *
 * Existing seed orders are intentionally left untouched on re-run so the
 * reservation engine never double-decrements stock.
 *
 * Prerequisite: the running user must have the Fulfillment_Operations_Admin
 * permission set because the reservation engine enforces USER_MODE field-level
 * security.
 */
System.debug('Seed started: ' + DateTime.now());

// ---------------------------------------------------------------------------
// 1. Warehouses (external id: Code__c)
// ---------------------------------------------------------------------------
List<Warehouse__c> warehouses = new List<Warehouse__c>{
    new Warehouse__c(Name = 'North Distribution Center', Code__c = 'WH-NORTH', Region__c = 'North', Priority__c = 1, Is_Active__c = true),
    new Warehouse__c(Name = 'South Distribution Center', Code__c = 'WH-SOUTH', Region__c = 'South', Priority__c = 1, Is_Active__c = true),
    new Warehouse__c(Name = 'Global Fulfillment Hub', Code__c = 'WH-GLOBAL', Region__c = 'Global', Priority__c = 2, Is_Active__c = true)
};
Database.upsert(warehouses, Warehouse__c.Code__c, false);

Map<String, Warehouse__c> warehousesByCode = new Map<String, Warehouse__c>();
for (Warehouse__c warehouse : [
    SELECT Id, Name, Code__c, Region__c
    FROM Warehouse__c
    WHERE Code__c IN ('WH-NORTH', 'WH-SOUTH', 'WH-GLOBAL')
]) {
    warehousesByCode.put(warehouse.Code__c, warehouse);
}

// ---------------------------------------------------------------------------
// 2. Products (natural key: StockKeepingUnit)
// ---------------------------------------------------------------------------
Map<String, String> productNamesBySku = new Map<String, String>{
    'FUL-ALPHA' => 'Aurora Desk Lamp',
    'FUL-BRAVO' => 'Bravo Ergonomic Chair',
    'FUL-CHARLIE' => 'Charlie Standing Desk',
    'FUL-DELTA' => 'Delta Monitor Arm'
};

Set<String> seedSkus = productNamesBySku.keySet();
Map<String, Product2> productsBySku = new Map<String, Product2>();
for (Product2 product : [
    SELECT Id, Name, StockKeepingUnit
    FROM Product2
    WHERE StockKeepingUnit IN :seedSkus
]) {
    productsBySku.put(product.StockKeepingUnit, product);
}

List<Product2> productsToInsert = new List<Product2>();
for (String sku : seedSkus) {
    if (!productsBySku.containsKey(sku)) {
        productsToInsert.add(new Product2(
            Name = productNamesBySku.get(sku),
            StockKeepingUnit = sku,
            IsActive = true
        ));
    }
}
if (!productsToInsert.isEmpty()) {
    insert productsToInsert;
    for (Product2 product : productsToInsert) {
        productsBySku.put(product.StockKeepingUnit, product);
    }
}

// ---------------------------------------------------------------------------
// 3. Pricebook entries (Standard first, then the active pricebook)
// ---------------------------------------------------------------------------
Pricebook2 standardPricebook = [SELECT Id FROM Pricebook2 WHERE IsStandard = true LIMIT 1];

// Prefer an active standard pricebook, then any other active pricebook, and
// finally create a dedicated demo pricebook so orders always have a valid one.
Pricebook2 salesPricebook;
for (Pricebook2 candidate : [
    SELECT Id, Name, IsStandard
    FROM Pricebook2
    WHERE IsActive = true
]) {
    if (salesPricebook == null || (candidate.IsStandard && !salesPricebook.IsStandard)) {
        salesPricebook = candidate;
    }
}
if (salesPricebook == null) {
    salesPricebook = new Pricebook2(Name = 'Fulfillment Demo Pricebook', IsActive = true);
    insert salesPricebook;
}

Set<Id> pricebookIds = new Set<Id>{ standardPricebook.Id, salesPricebook.Id };
Set<Id> productIds = new Set<Id>();
for (Product2 product : productsBySku.values()) {
    productIds.add(product.Id);
}

Map<String, PricebookEntry> entriesByKey = new Map<String, PricebookEntry>();
for (PricebookEntry entry : [
    SELECT Id, Pricebook2Id, Product2Id
    FROM PricebookEntry
    WHERE Pricebook2Id IN :pricebookIds AND Product2Id IN :productIds
]) {
    entriesByKey.put(String.valueOf(entry.Pricebook2Id) + '|' + String.valueOf(entry.Product2Id), entry);
}

List<PricebookEntry> entriesToInsert = new List<PricebookEntry>();
for (Product2 product : productsBySku.values()) {
    String standardKey = String.valueOf(standardPricebook.Id) + '|' + String.valueOf(product.Id);
    if (!entriesByKey.containsKey(standardKey)) {
        entriesToInsert.add(new PricebookEntry(
            Pricebook2Id = standardPricebook.Id,
            Product2Id = product.Id,
            UnitPrice = 25,
            IsActive = true
        ));
    }
    if (salesPricebook.Id != standardPricebook.Id) {
        String salesKey = String.valueOf(salesPricebook.Id) + '|' + String.valueOf(product.Id);
        if (!entriesByKey.containsKey(salesKey)) {
            entriesToInsert.add(new PricebookEntry(
                Pricebook2Id = salesPricebook.Id,
                Product2Id = product.Id,
                UnitPrice = 25,
                IsActive = true
            ));
        }
    }
}
if (!entriesToInsert.isEmpty()) {
    insert entriesToInsert;
    for (PricebookEntry entry : entriesToInsert) {
        entriesByKey.put(String.valueOf(entry.Pricebook2Id) + '|' + String.valueOf(entry.Product2Id), entry);
    }
}

Map<Id, PricebookEntry> salesEntriesByProduct = new Map<Id, PricebookEntry>();
for (PricebookEntry entry : entriesByKey.values()) {
    if (entry.Pricebook2Id == salesPricebook.Id) {
        salesEntriesByProduct.put(entry.Product2Id, entry);
    }
}

// ---------------------------------------------------------------------------
// 4. Inventory lanes (external id: Composite_Key__c)
//    12 = 4 products x 3 warehouses. Existing lanes keep their live quantities.
// ---------------------------------------------------------------------------
Map<String, Decimal> availableByWarehouseAndSku = new Map<String, Decimal>{
    'WH-NORTH|FUL-ALPHA' => 120,
    'WH-NORTH|FUL-BRAVO' => 80,
    'WH-NORTH|FUL-CHARLIE' => 40,
    'WH-NORTH|FUL-DELTA' => 60,
    'WH-SOUTH|FUL-ALPHA' => 60,
    'WH-SOUTH|FUL-BRAVO' => 40,
    'WH-SOUTH|FUL-CHARLIE' => 100,
    'WH-SOUTH|FUL-DELTA' => 50,
    'WH-GLOBAL|FUL-ALPHA' => 30,
    'WH-GLOBAL|FUL-BRAVO' => 30,
    'WH-GLOBAL|FUL-CHARLIE' => 30,
    'WH-GLOBAL|FUL-DELTA' => 20
};

Set<String> existingLaneKeys = new Set<String>();
for (Inventory_Item__c lane : [
    SELECT Id, Composite_Key__c
    FROM Inventory_Item__c
    WHERE Composite_Key__c IN :availableByWarehouseAndSku.keySet()
]) {
    existingLaneKeys.add(lane.Composite_Key__c);
}

List<Inventory_Item__c> lanesToInsert = new List<Inventory_Item__c>();
for (String laneKey : availableByWarehouseAndSku.keySet()) {
    if (existingLaneKeys.contains(laneKey)) {
        continue;
    }
    List<String> parts = laneKey.split('\\|');
    Warehouse__c warehouse = warehousesByCode.get(parts[0]);
    Product2 product = productsBySku.get(parts[1]);
    if (warehouse == null || product == null) {
        continue;
    }
    lanesToInsert.add(new Inventory_Item__c(
        Name = product.Name + ' @ ' + warehouse.Code__c,
        Warehouse__c = warehouse.Id,
        Product__c = product.Id,
        Composite_Key__c = laneKey,
        Available_Quantity__c = availableByWarehouseAndSku.get(laneKey),
        Reserved_Quantity__c = 0,
        Reorder_Threshold__c = 15
    ));
}
if (!lanesToInsert.isEmpty()) {
    insert lanesToInsert;
}
System.debug('Inventory lanes created: ' + lanesToInsert.size());

// ---------------------------------------------------------------------------
// 5. Demo account + 10 orders
//    Orders 1-6 succeed; orders 7-10 are deliberately impossible to fulfill.
// ---------------------------------------------------------------------------
List<Account> demoAccounts = [SELECT Id FROM Account WHERE Name = 'Fulfillment Demo Account' LIMIT 1];
Account demoAccount;
if (demoAccounts.isEmpty()) {
    demoAccount = new Account(Name = 'Fulfillment Demo Account');
    insert demoAccount;
} else {
    demoAccount = demoAccounts[0];
}

List<Map<String, Object>> orderSpecs = new List<Map<String, Object>>{
    new Map<String, Object>{ 'externalId' => 'SEED-ORD-01', 'region' => 'North', 'sku' => 'FUL-ALPHA', 'quantity' => 10 },
    new Map<String, Object>{ 'externalId' => 'SEED-ORD-02', 'region' => 'North', 'sku' => 'FUL-BRAVO', 'quantity' => 15 },
    new Map<String, Object>{ 'externalId' => 'SEED-ORD-03', 'region' => 'South', 'sku' => 'FUL-CHARLIE', 'quantity' => 20 },
    new Map<String, Object>{ 'externalId' => 'SEED-ORD-04', 'region' => 'South', 'sku' => 'FUL-DELTA', 'quantity' => 10 },
    new Map<String, Object>{ 'externalId' => 'SEED-ORD-05', 'region' => 'North', 'sku' => 'FUL-CHARLIE', 'quantity' => 5 },
    new Map<String, Object>{ 'externalId' => 'SEED-ORD-06', 'region' => 'East', 'sku' => 'FUL-ALPHA', 'quantity' => 8 },
    new Map<String, Object>{ 'externalId' => 'SEED-ORD-07', 'region' => 'West', 'sku' => 'FUL-DELTA', 'quantity' => 25 },
    new Map<String, Object>{ 'externalId' => 'SEED-ORD-08', 'region' => 'North', 'sku' => 'FUL-BRAVO', 'quantity' => 500 },
    new Map<String, Object>{ 'externalId' => 'SEED-ORD-09', 'region' => 'South', 'sku' => 'FUL-ALPHA', 'quantity' => 500 },
    new Map<String, Object>{ 'externalId' => 'SEED-ORD-10', 'region' => 'Global', 'sku' => 'FUL-CHARLIE', 'quantity' => 200 }
};

Set<String> seedOrderExternalIds = new Set<String>();
for (Map<String, Object> spec : orderSpecs) {
    seedOrderExternalIds.add((String) spec.get('externalId'));
}

Set<String> existingOrderExternalIds = new Set<String>();
for (Order order : [
    SELECT Id, External_Id__c
    FROM Order
    WHERE External_Id__c IN :seedOrderExternalIds
]) {
    existingOrderExternalIds.add(order.External_Id__c);
}

List<Order> ordersToInsert = new List<Order>();
Map<String, Map<String, Object>> specsByExternalId = new Map<String, Map<String, Object>>();
for (Map<String, Object> spec : orderSpecs) {
    String externalId = (String) spec.get('externalId');
    specsByExternalId.put(externalId, spec);
    if (!existingOrderExternalIds.contains(externalId)) {
        ordersToInsert.add(new Order(
            AccountId = demoAccount.Id,
            Pricebook2Id = salesPricebook.Id,
            EffectiveDate = Date.today(),
            Status = 'Draft',
            Region__c = (String) spec.get('region'),
            External_Id__c = externalId,
            Description = 'Fulfillment Engine demo order ' + externalId,
            Fulfillment_Status__c = null
        ));
    }
}

if (!ordersToInsert.isEmpty()) {
    insert ordersToInsert;

    List<OrderItem> orderItemsToInsert = new List<OrderItem>();
    for (Order order : ordersToInsert) {
        Map<String, Object> spec = specsByExternalId.get(order.External_Id__c);
        Product2 product = productsBySku.get((String) spec.get('sku'));
        PricebookEntry entry = salesEntriesByProduct.get(product.Id);
        orderItemsToInsert.add(new OrderItem(
            OrderId = order.Id,
            Product2Id = product.Id,
            PricebookEntryId = entry.Id,
            Quantity = (Decimal) spec.get('quantity'),
            UnitPrice = 25,
            Reservation_Status__c = 'Pending'
        ));
    }
    insert orderItemsToInsert;

    // Flipping to Pending is what drives the reservation trigger. The service
    // reserves everything it can and backorders the rest in one transaction.
    List<Order> pendingOrders = new List<Order>();
    for (Order order : ordersToInsert) {
        pendingOrders.add(new Order(Id = order.Id, Fulfillment_Status__c = 'Pending'));
    }
    update pendingOrders;
}

System.debug('Orders created: ' + ordersToInsert.size());
System.debug('Orders already present (skipped): ' + existingOrderExternalIds.size());

Map<String, Integer> statusCounts = new Map<String, Integer>();
for (Order order : [
    SELECT Id, External_Id__c, Fulfillment_Status__c, Assigned_Warehouse__c, Backorder_Reason__c
    FROM Order
    WHERE External_Id__c IN :seedOrderExternalIds
    ORDER BY External_Id__c
]) {
    String status = order.Fulfillment_Status__c == null ? 'null' : order.Fulfillment_Status__c;
    statusCounts.put(status, (statusCounts.containsKey(status) ? statusCounts.get(status) : 0) + 1);
    System.debug(order.External_Id__c + ' -> ' + status +
        (String.isBlank(order.Backorder_Reason__c) ? '' : ' (' + order.Backorder_Reason__c + ')'));
}
System.debug('Fulfillment status summary: ' + statusCounts);

// ---------------------------------------------------------------------------
// 6. Schedule the hourly backorder reallocation job (idempotent)
// ---------------------------------------------------------------------------
for (CronTrigger existingJob : [
    SELECT Id
    FROM CronTrigger
    WHERE CronJobDetail.Name = :BackorderReallocationScheduler.JOB_NAME
]) {
    try {
        System.abortJob(existingJob.Id);
    } catch (Exception ex) {
        System.debug(LoggingLevel.WARN, 'Could not abort scheduled job: ' + ex.getMessage());
    }
}
String jobId = System.schedule(
    BackorderReallocationScheduler.JOB_NAME,
    BackorderReallocationScheduler.CRON_EXPRESSION,
    new BackorderReallocationScheduler()
);
System.debug('Scheduled backorder reallocation job: ' + jobId);
System.debug('Seed finished.');
