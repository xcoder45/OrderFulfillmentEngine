/**
 * Schedulable entry point for the hourly backorder reallocation job.
 *
 * The batch size comes from Fulfillment_Setting.Default.Backorder_Batch_Size__c
 * and is clamped to a safe range so a bad metadata value can never break the job.
 */
public with sharing class BackorderReallocationScheduler implements Schedulable {
    public static final String JOB_NAME = 'Backorder Reallocation (Hourly)';
    public static final String CRON_EXPRESSION = '0 0 * * * ?';
    public static final Integer DEFAULT_BATCH_SIZE = 50;
    public static final Integer MAX_BATCH_SIZE = 2000;

    public void execute(SchedulableContext context) {
        Database.executeBatch(new BackorderReallocationBatch(), resolveBatchSize());
    }

    private static Integer resolveBatchSize() {
        Fulfillment_Setting__mdt setting = loadSetting();
        Decimal configured = setting == null ? null : setting.Backorder_Batch_Size__c;
        return normalizeBatchSize(configured);
    }

    /**
     * Guard against null, zero, negative and oversized metadata values.
     */
    @TestVisible
    private static Integer normalizeBatchSize(Decimal configured) {
        if (configured == null || configured <= 0) {
            return DEFAULT_BATCH_SIZE;
        }
        Integer batchSize = configured.intValue();
        return batchSize > MAX_BATCH_SIZE ? MAX_BATCH_SIZE : batchSize;
    }

    /**
     * getAll() returns an empty map when the custom metadata record is missing,
     * so a partially configured org falls back to the default batch size instead
     * of failing the scheduled job.
     */
    private static Fulfillment_Setting__mdt loadSetting() {
        return Fulfillment_Setting__mdt.getAll().get('Default');
    }
}
