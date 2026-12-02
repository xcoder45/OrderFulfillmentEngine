/**
 * Append-only audit writer. The Fulfillment_Audit__c object is deliberately
 * read/create only in the Fulfillment_Operations_Admin permission set.
 */
public with sharing class FulfillmentAuditService {
    public static void log(Id orderId, Id warehouseId, String eventType, String details) {
        logAll(new List<Fulfillment_Audit__c>{
            new Fulfillment_Audit__c(
                Order__c = orderId,
                Warehouse__c = warehouseId,
                Event_Type__c = eventType,
                Details__c = details
            )
        });
    }

    public static void logAll(List<Fulfillment_Audit__c> audits) {
        if (audits == null || audits.isEmpty()) {
            return;
        }
        DateTime processedAt = DateTime.now();
        for (Fulfillment_Audit__c audit : audits) {
            if (audit.Processed_At__c == null) {
                audit.Processed_At__c = processedAt;
            }
        }
        FulfillmentSecurity.insertAsUser(audits);
    }
}
