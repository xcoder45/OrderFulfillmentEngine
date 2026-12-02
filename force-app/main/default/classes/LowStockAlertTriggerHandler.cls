/**
 * Subscriber for Low_Stock_Alert__e. Creates an immutable audit entry so the
 * command center timeline can surface replenishment signals.
 *
 * Failures are swallowed deliberately: an alert audit must never poison the
 * platform-event delivery channel and trigger endless retries.
 */
public with sharing class LowStockAlertTriggerHandler extends FulfillmentTriggerHandler {
    public override String getName() {
        return 'LowStockAlertTriggerHandler';
    }

    public override void afterInsert() {
        List<Low_Stock_Alert__e> events = new List<Low_Stock_Alert__e>();
        Set<Id> inventoryItemIds = new Set<Id>();

        for (SObject record : Trigger.new) {
            Low_Stock_Alert__e alert = (Low_Stock_Alert__e) record;
            events.add(alert);
            Id itemId = FulfillmentSecurity.parseId(alert.Inventory_Item_Id__c);
            if (itemId != null) {
                inventoryItemIds.add(itemId);
            }
        }

        Map<Id, Inventory_Item__c> itemsById = new Map<Id, Inventory_Item__c>();
        if (!inventoryItemIds.isEmpty()) {
            for (Inventory_Item__c item : [
                SELECT Id, Warehouse__c, Warehouse__r.Code__c
                FROM Inventory_Item__c
                WHERE Id IN :inventoryItemIds
                WITH USER_MODE
            ]) {
                itemsById.put(item.Id, item);
            }
        }

        List<Fulfillment_Audit__c> audits = new List<Fulfillment_Audit__c>();
        for (Low_Stock_Alert__e alert : events) {
            Id itemId = FulfillmentSecurity.parseId(alert.Inventory_Item_Id__c);
            Inventory_Item__c item = itemId == null ? null : itemsById.get(itemId);
            audits.add(new Fulfillment_Audit__c(
                Warehouse__c = item == null ? null : item.Warehouse__c,
                Event_Type__c = 'Low_Stock_Alert',
                Details__c = 'Low stock alert for ' + alert.Product_Name__c +
                    ' at warehouse ' + alert.Warehouse_Code__c +
                    '. Remaining available quantity: ' + alert.Remaining_Qty__c + '.'
            ));
        }

        if (!audits.isEmpty()) {
            try {
                FulfillmentAuditService.logAll(audits);
            } catch (Exception ex) {
                System.debug(LoggingLevel.WARN, 'Unable to persist low stock audit: ' + ex.getMessage());
            }
        }
    }
}
