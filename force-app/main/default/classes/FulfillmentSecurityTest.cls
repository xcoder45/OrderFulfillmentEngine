@IsTest
private class FulfillmentSecurityTest {
    @IsTest
    static void parseIdHandlesValidAndInvalidValues() {
        Account account = FulfillmentTestDataFactory.createAccount();

        System.assertEquals(account.Id, FulfillmentSecurity.parseId(String.valueOf(account.Id)));
        System.assertEquals(null, FulfillmentSecurity.parseId(null));
        System.assertEquals(null, FulfillmentSecurity.parseId(''));
        System.assertEquals(null, FulfillmentSecurity.parseId('   '));
        System.assertEquals(null, FulfillmentSecurity.parseId('not-an-id'));
    }

    @IsTest
    static void truncateRespectsFieldLength() {
        System.assertEquals(null, FulfillmentSecurity.truncate(null, 10));
        System.assertEquals('short', FulfillmentSecurity.truncate('short', 10));
        System.assertEquals('abcde...', FulfillmentSecurity.truncate('abcdefghij', 8));
        System.assertEquals('abcdefghij', FulfillmentSecurity.truncate('abcdefghij', 3));
        System.assertEquals('abcdefghij', FulfillmentSecurity.truncate('abcdefghij', null));
    }

    @IsTest
    static void dmlHelpersIgnoreEmptyCollections() {
        FulfillmentSecurity.insertAsUser(null);
        FulfillmentSecurity.insertAsUser(new List<SObject>());
        FulfillmentSecurity.updateAsUser(null);
        FulfillmentSecurity.updateAsUser(new List<SObject>());
        System.assert(true);
    }

    @IsTest
    static void dmlHelpersInsertAndUpdateAsUser() {
        FulfillmentSecurity.insertAsUser(new List<Warehouse__c>{
            new Warehouse__c(
                Name = 'Security Warehouse',
                Code__c = 'SEC-WH',
                Region__c = 'North',
                Priority__c = 1,
                Is_Active__c = true
            )
        });

        Warehouse__c warehouse = [
            SELECT Id, Name
            FROM Warehouse__c
            WHERE Code__c = 'SEC-WH'
            LIMIT 1
        ];

        FulfillmentSecurity.updateAsUser(new List<Warehouse__c>{
            new Warehouse__c(Id = warehouse.Id, Name = 'Security Warehouse Updated')
        });

        System.assertEquals(
            'Security Warehouse Updated',
            [SELECT Name FROM Warehouse__c WHERE Id = :warehouse.Id].Name
        );
    }

    @IsTest
    static void auditServiceWritesTimelineEntries() {
        FulfillmentTestDataFactory.Scenario scenario = FulfillmentTestDataFactory.buildScenario(
            'North',
            1,
            10,
            'Pending'
        );

        FulfillmentAuditService.log(
            scenario.order.Id,
            scenario.warehouse.Id,
            'Low_Stock_Alert',
            'Manual audit entry for testing.'
        );

        List<Fulfillment_Audit__c> audits = [
            SELECT Id, Event_Type__c, Details__c, Processed_At__c, Order__c, Warehouse__c
            FROM Fulfillment_Audit__c
            WHERE Order__c = :scenario.order.Id
            AND Event_Type__c = 'Low_Stock_Alert'
        ];
        System.assertEquals(1, audits.size());
        System.assertEquals('Manual audit entry for testing.', audits[0].Details__c);
        System.assertNotEquals(null, audits[0].Processed_At__c);
    }

    @IsTest
    static void auditServicePreservesExplicitProcessedAt() {
        DateTime explicitTime = DateTime.newInstance(2026, 1, 2, 3, 4, 5);
        FulfillmentAuditService.logAll(new List<Fulfillment_Audit__c>{
            new Fulfillment_Audit__c(
                Event_Type__c = 'Released',
                Details__c = 'Explicit timestamp test.',
                Processed_At__c = explicitTime
            )
        });

        List<Fulfillment_Audit__c> audits = [
            SELECT Processed_At__c
            FROM Fulfillment_Audit__c
            WHERE Event_Type__c = 'Released'
            AND Processed_At__c = :explicitTime
        ];
        System.assertEquals(1, audits.size());
        System.assertEquals(explicitTime.getTime(), audits[0].Processed_At__c.getTime());
    }

    @IsTest
    static void auditServiceIgnoresEmptyCollections() {
        FulfillmentAuditService.logAll(null);
        FulfillmentAuditService.logAll(new List<Fulfillment_Audit__c>());
        System.assert(true);
    }

    @IsTest
    static void securityExceptionCarriesMessage() {
        FulfillmentSecurityException ex = new FulfillmentSecurityException('Access denied');
        System.assertEquals('Access denied', ex.getMessage());
    }

    @IsTest
    static void restrictedUserCannotBypassFieldLevelSecurity() {
        Profile profile = [
            SELECT Id
            FROM Profile
            WHERE Name = 'Standard User'
            LIMIT 1
        ];
        User restrictedUser = new User(
            Alias = 'secusr',
            Email = 'fulfillment.security.test@example.com',
            EmailEncodingKey = 'UTF-8',
            LastName = 'Security Test',
            LanguageLocaleKey = 'en_US',
            LocaleSidKey = 'en_US',
            ProfileId = profile.Id,
            TimeZoneSidKey = 'America/Los_Angeles',
            Username = 'fulfillment.security.' + DateTime.now().getTime() + '@example.com'
        );
        insert restrictedUser;

        Boolean accessDenied = false;
        System.runAs(restrictedUser) {
            try {
                FulfillmentSecurity.insertAsUser(new List<Warehouse__c>{
                    new Warehouse__c(Name = 'Blocked Warehouse', Code__c = 'BLOCKED')
                });
            } catch (Exception ex) {
                accessDenied = true;
            }
        }
        System.assert(accessDenied, 'A restricted user must not be able to insert protected records.');
    }
}
