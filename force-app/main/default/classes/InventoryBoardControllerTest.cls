@IsTest
private class InventoryBoardControllerTest {
    private static InventoryBoardController.WarehouseView findWarehouse(
        List<InventoryBoardController.WarehouseView> views,
        Id warehouseId
    ) {
        for (InventoryBoardController.WarehouseView view : views) {
            if (view.id == warehouseId) {
                return view;
            }
        }
        return null;
    }

    private static InventoryBoardController.InventoryItemView findItem(
        InventoryBoardController.WarehouseView view,
        Id itemId
    ) {
        for (InventoryBoardController.InventoryItemView item : view.items) {
            if (item.id == itemId) {
                return item;
            }
        }
        return null;
    }

    @IsTest
    static void boardReportsLowStockAndProgress() {
        FulfillmentTestDataFactory.Scenario scenario = FulfillmentTestDataFactory.buildScenario(
            'North',
            1,
            50,
            'Pending'
        );
        Product2 lowProduct = FulfillmentTestDataFactory.createProduct();
        Inventory_Item__c lowStock = FulfillmentTestDataFactory.createInventory(
            scenario.warehouse.Id,
            lowProduct.Id,
            2,
            5
        );
        Product2 emptyProduct = FulfillmentTestDataFactory.createProduct();
        Inventory_Item__c emptyStock = FulfillmentTestDataFactory.createInventory(
            scenario.warehouse.Id,
            emptyProduct.Id,
            0,
            5
        );

        List<InventoryBoardController.WarehouseView> views =
            InventoryBoardController.getWarehouseBoard();

        InventoryBoardController.WarehouseView view = findWarehouse(views, scenario.warehouse.Id);
        System.assertNotEquals(null, view);
        System.assertEquals(52, view.totalAvailable);
        System.assertEquals(2, view.lowStockCount);
        System.assertEquals(3, view.items.size());

        for (Integer i = 0; i < view.items.size() - 1; i++) {
            System.assert(
                view.items[i].productName.compareTo(view.items[i + 1].productName) <= 0,
                'Inventory items must be sorted by product name.'
            );
        }

        InventoryBoardController.InventoryItemView healthy = findItem(view, scenario.inventory.Id);
        System.assertEquals(false, healthy.lowStock);
        System.assertEquals('success', healthy.progressVariant);
        System.assertEquals(100, healthy.stockPercent);

        InventoryBoardController.InventoryItemView low = findItem(view, lowStock.Id);
        System.assertEquals(true, low.lowStock);
        System.assertEquals('warning', low.progressVariant);
        System.assertEquals(2, low.availableQuantity);
        System.assertEquals(5, low.reorderThreshold);

        InventoryBoardController.InventoryItemView empty = findItem(view, emptyStock.Id);
        System.assertEquals(true, empty.lowStock);
        System.assertEquals(0, empty.stockPercent);
    }

    @IsTest
    static void inactiveWarehousesAreExcluded() {
        Warehouse__c inactive = FulfillmentTestDataFactory.createWarehouse(
            'WH-HIDDEN',
            'North',
            1,
            false
        );
        List<InventoryBoardController.WarehouseView> views =
            InventoryBoardController.getWarehouseBoard();
        System.assertEquals(null, findWarehouse(views, inactive.Id));
    }

    @IsTest
    static void activeWarehouseWithoutInventoryReturnsEmptyBoard() {
        Warehouse__c warehouse = FulfillmentTestDataFactory.createWarehouse('North', 1);

        List<InventoryBoardController.WarehouseView> views =
            InventoryBoardController.getWarehouseBoard();
        InventoryBoardController.WarehouseView view = findWarehouse(views, warehouse.Id);

        System.assertNotEquals(null, view);
        System.assertEquals(0, view.totalAvailable);
        System.assertEquals(0, view.lowStockCount);
        System.assertEquals(0, view.items.size());
    }

    @IsTest
    static void restockIncreasesAvailableQuantity() {
        FulfillmentTestDataFactory.Scenario scenario = FulfillmentTestDataFactory.buildScenario(
            'North',
            1,
            10,
            2,
            'Pending'
        );

        InventoryBoardController.InventoryItemView view =
            InventoryBoardController.restock(scenario.inventory.Id, 50);

        System.assertEquals(60, view.availableQuantity);
        System.assertEquals(false, view.lowStock);
        System.assertEquals(
            60,
            FulfillmentTestDataFactory.reloadInventory(scenario.inventory.Id).Available_Quantity__c
        );
    }

    @IsTest
    static void restockRejectsInvalidInventoryId() {
        try {
            InventoryBoardController.restock(null, 50);
            System.assert(false, 'Expected an AuraHandledException.');
        } catch (AuraHandledException ex) {
            System.assert(ex.getMessage().contains('Inventory item id is required'));
        }
    }

    @IsTest
    static void restockRejectsInvalidQuantities() {
        Inventory_Item__c item = FulfillmentTestDataFactory.createInventory(
            FulfillmentTestDataFactory.createWarehouse('North', 1).Id,
            FulfillmentTestDataFactory.createProduct().Id,
            10,
            2
        );

        try {
            InventoryBoardController.restock(item.Id, 0);
            System.assert(false, 'Expected an AuraHandledException.');
        } catch (AuraHandledException ex) {
            System.assert(ex.getMessage().contains('greater than zero'));
        }

        try {
            InventoryBoardController.restock(item.Id, -5);
            System.assert(false, 'Expected an AuraHandledException.');
        } catch (AuraHandledException ex) {
            System.assert(ex.getMessage().contains('greater than zero'));
        }

        try {
            InventoryBoardController.restock(item.Id, 5001);
            System.assert(false, 'Expected an AuraHandledException.');
        } catch (AuraHandledException ex) {
            System.assert(ex.getMessage().contains('cannot exceed'));
        }
    }

    @IsTest
    static void restockRejectsMissingInventory() {
        Warehouse__c warehouse = FulfillmentTestDataFactory.createWarehouse('North', 1);

        try {
            InventoryBoardController.restock(warehouse.Id, 50);
            System.assert(false, 'Expected an AuraHandledException.');
        } catch (AuraHandledException ex) {
            System.assert(ex.getMessage().contains('not found'));
        }
    }
}
