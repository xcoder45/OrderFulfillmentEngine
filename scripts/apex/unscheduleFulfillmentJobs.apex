/**
 * Removes the scheduled backorder reallocation job created by the seed script.
 *
 * Run with:
 *   sf apex run --file scripts/apex/unscheduleFulfillmentJobs.apex --target-org SyncDevOrg
 */
Integer aborted = 0;
for (CronTrigger scheduledJob : [
    SELECT Id, CronJobDetail.Name
    FROM CronTrigger
    WHERE CronJobDetail.Name = :BackorderReallocationScheduler.JOB_NAME
]) {
    try {
        System.abortJob(scheduledJob.Id);
        aborted++;
        System.debug('Aborted ' + scheduledJob.CronJobDetail.Name + ' (' + scheduledJob.Id + ').');
    } catch (Exception ex) {
        System.debug(LoggingLevel.WARN, 'Failed to abort ' + scheduledJob.Id + ': ' + ex.getMessage());
    }
}
System.debug('Scheduled fulfillment jobs aborted: ' + aborted);
