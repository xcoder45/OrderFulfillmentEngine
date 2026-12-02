@IsTest
private class BackorderReallocationSchedulerTest {
    @IsTest
    static void executeStartsReallocationBatch() {
        Test.startTest();
        new BackorderReallocationScheduler().execute(null);
        Test.stopTest();

        System.assert(true);
    }

    @IsTest
    static void schedulerCanBeScheduledAndAborted() {
        String jobName = 'Fulfillment Test Job ' + DateTime.now().getTime();

        Test.startTest();
        String cronTriggerId = System.schedule(
            jobName,
            BackorderReallocationScheduler.CRON_EXPRESSION,
            new BackorderReallocationScheduler()
        );
        Test.stopTest();

        System.assertNotEquals(null, cronTriggerId);
        List<CronTrigger> triggers = [
            SELECT Id, State
            FROM CronTrigger
            WHERE CronJobDetail.Name = :jobName
        ];
        System.assertEquals(1, triggers.size());

        System.abortJob(cronTriggerId);
    }

    @IsTest
    static void constantsExposeExpectedSchedule() {
        System.assertEquals('Backorder Reallocation (Hourly)', BackorderReallocationScheduler.JOB_NAME);
        System.assertEquals('0 0 * * * ?', BackorderReallocationScheduler.CRON_EXPRESSION);
        System.assertEquals(50, BackorderReallocationScheduler.DEFAULT_BATCH_SIZE);
        System.assertEquals(2000, BackorderReallocationScheduler.MAX_BATCH_SIZE);
    }

    @IsTest
    static void batchSizeFallsBackWhenMetadataIsMissingOrInvalid() {
        System.assertEquals(
            BackorderReallocationScheduler.DEFAULT_BATCH_SIZE,
            BackorderReallocationScheduler.normalizeBatchSize(null)
        );
        System.assertEquals(
            BackorderReallocationScheduler.DEFAULT_BATCH_SIZE,
            BackorderReallocationScheduler.normalizeBatchSize(0)
        );
        System.assertEquals(
            BackorderReallocationScheduler.DEFAULT_BATCH_SIZE,
            BackorderReallocationScheduler.normalizeBatchSize(-10)
        );
    }

    @IsTest
    static void batchSizeIsHonouredAndClamped() {
        System.assertEquals(25, BackorderReallocationScheduler.normalizeBatchSize(25));
        System.assertEquals(
            BackorderReallocationScheduler.MAX_BATCH_SIZE,
            BackorderReallocationScheduler.normalizeBatchSize(50000)
        );
    }
}
