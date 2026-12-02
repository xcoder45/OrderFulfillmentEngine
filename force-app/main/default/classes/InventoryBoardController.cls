/**
 * Apex controller for the warehouse inventory board LWC.
 */
public with sharing class InventoryBoardController {
    public class InventoryItemView {
        @AuraEnabled
        public Id id;
        @AuraEnabled
        public String productName;
        @AuraEnabled
        public String compositeKey;
        @AuraEnabled
        public Decimal availableQuantity;
        @AuraEnabled
        public Decimal reservedQuantity;
        @AuraEnabled
        public Decimal reorderThreshold;
        @AuraEnabled
        public Decimal stockPercent;
        @AuraEnabled
        public Boolean lowStock;
        @AuraEnabled
        public String progressVariant;
    }

    public class WarehouseView {
        @AuraEnabled
        public Id id;
        @AuraEnabled
        public String name;
        @AuraEnabled
        public String code;
        @AuraEnabled
        public String region;
        @AuraEnabled
        public Decimal priority;
        @AuraEnabled
        public Decimal totalAvailable;
        @AuraEnabled
        public Integer lowStockCount;
        @AuraEnabled
        public List<InventoryItemView> items;
    }

    private static final Decimal MAX_RESTOCK_QUANTITY = 5000;

    @AuraEnabled
    public static List<WarehouseView> getWarehouseBoard() {
        List<WarehouseView> views = new List<WarehouseView>();

        List<Warehouse__c> warehouses = [
            SELECT Id, Name, Code__c, Region__c, Priority__c,
                   (SELECT Id, Composite_Key__c, Product__r.Name, Available_Quantity__c,
                           Reserved_Quantity__c, Reorder_Threshold__c
                    FROM Inventory_Items__r)
            FROM Warehouse__c
            WHERE Is_Active__c = true
            WITH USER_MODE
            ORDER BY Priority__c ASC NULLS LAST, Name ASC
        ];

        for (Warehouse__c warehouse : warehouses) {
            WarehouseView view = new WarehouseView();
            view.id = warehouse.Id;
            view.name = warehouse.Name;
            view.code = warehouse.Code__c;
            view.region = warehouse.Region__c;
            view.priority = warehouse.Priority__c;
            view.items = new List<InventoryItemView>();
            view.totalAvailable = 0;
            view.lowStockCount = 0;

            List<Inventory_Item__c> items = new List<Inventory_Item__c>(warehouse.Inventory_Items__r);
            items.sort(new InventoryItemComparator());

            for (Inventory_Item__c item : items) {
                InventoryItemView itemView = toItemView(item);
                view.items.add(itemView);
                view.totalAvailable += itemView.availableQuantity;
                if (itemView.lowStock) {
                    view.lowStockCount++;
                }
            }

            views.add(view);
        }

        return views;
    }

    @AuraEnabled
    public static InventoryItemView restock(Id inventoryItemId, Decimal quantity) {
        if (inventoryItemId == null) {
            throw auraError('Inventory item id is required.');
        }
        if (quantity == null || quantity <= 0) {
            throw auraError('Restock quantity must be greater than zero.');
        }
        if (quantity > MAX_RESTOCK_QUANTITY) {
            throw auraError('Restock quantity cannot exceed ' + MAX_RESTOCK_QUANTITY.toPlainString() + '.');
        }

        List<Inventory_Item__c> items = [
            SELECT Id, Composite_Key__c, Product__r.Name, Available_Quantity__c,
                   Reserved_Quantity__c, Reorder_Threshold__c
            FROM Inventory_Item__c
            WHERE Id = :inventoryItemId
            WITH USER_MODE
            FOR UPDATE
        ];
        if (items.isEmpty()) {
            throw auraError('Inventory item not found or not accessible.');
        }

        Inventory_Item__c item = items[0];
        Decimal newAvailable = nvl(item.Available_Quantity__c) + quantity;

        FulfillmentSecurity.updateAsUser(new List<Inventory_Item__c>{
            new Inventory_Item__c(Id = item.Id, Available_Quantity__c = newAvailable)
        });

        item.Available_Quantity__c = newAvailable;
        return toItemView(item);
    }

    private static InventoryItemView toItemView(Inventory_Item__c item) {
        InventoryItemView view = new InventoryItemView();
        view.id = item.Id;
        view.compositeKey = item.Composite_Key__c;
        view.productName = item.Product__r == null ? 'Unknown product' : item.Product__r.Name;
        view.availableQuantity = nvl(item.Available_Quantity__c);
        view.reservedQuantity = nvl(item.Reserved_Quantity__c);
        view.reorderThreshold = nvl(item.Reorder_Threshold__c);
        view.lowStock = view.availableQuantity <= view.reorderThreshold;
        view.stockPercent = calculateStockPercent(view.availableQuantity, view.reservedQuantity);
        view.progressVariant = view.lowStock ? 'warning' : 'success';
        return view;
    }

    private static Decimal calculateStockPercent(Decimal available, Decimal reserved) {
        Decimal total = nvl(available) + nvl(reserved);
        if (total <= 0) {
            return 0;
        }
        Decimal percent = ((nvl(available) / total) * 100).setScale(0, RoundingMode.HALF_UP);
        if (percent < 0) {
            return 0;
        }
        if (percent > 100) {
            return 100;
        }
        return percent;
    }

    private static Decimal nvl(Decimal value) {
        return value == null ? 0 : value;
    }

    private static AuraHandledException auraError(String message) {
        AuraHandledException auraException = new AuraHandledException(message);
        auraException.setMessage(message);
        return auraException;
    }

    private class InventoryItemComparator implements Comparator<Inventory_Item__c> {
        public Integer compare(Inventory_Item__c left, Inventory_Item__c right) {
            String leftName = left.Product__r == null || left.Product__r.Name == null ? '' : left.Product__r.Name;
            String rightName = right.Product__r == null || right.Product__r.Name == null ? '' : right.Product__r.Name;
            return leftName.compareTo(rightName);
        }
    }
}
