/**
 * Centralised CRUD/FLS-safe DML helpers.
 *
 * All writes flow through Security.stripInaccessible() and Database DML executed
 * in USER_MODE, so the running user's object and field permissions are enforced.
 * Classes that call these helpers remain `with sharing` for record visibility.
 */
public with sharing class FulfillmentSecurity {
    /** Insert records after stripping inaccessible fields. */
    public static void insertAsUser(List<SObject> records) {
        if (records == null || records.isEmpty()) {
            return;
        }
        SObjectAccessDecision decision = Security.stripInaccessible(AccessType.CREATABLE, records);
        assertNoRemovedFields(decision);
        Database.insert(decision.getRecords(), AccessLevel.USER_MODE);
    }

    /** Update records after stripping inaccessible fields. */
    public static void updateAsUser(List<SObject> records) {
        if (records == null || records.isEmpty()) {
            return;
        }
        SObjectAccessDecision decision = Security.stripInaccessible(AccessType.UPDATABLE, records);
        assertNoRemovedFields(decision);
        Database.update(decision.getRecords(), AccessLevel.USER_MODE);
    }

    /** Parse a platform-event text id safely. */
    public static Id parseId(String value) {
        if (String.isBlank(value)) {
            return null;
        }
        try {
            return Id.valueOf(value.trim());
        } catch (Exception ex) {
            return null;
        }
    }

    /** Truncate text to fit a target field length. */
    public static String truncate(String value, Integer maxLength) {
        if (value == null || maxLength == null || maxLength <= 3) {
            return value;
        }
        if (value.length() <= maxLength) {
            return value;
        }
        return value.substring(0, maxLength - 3) + '...';
    }

    private static void assertNoRemovedFields(SObjectAccessDecision decision) {
        if (!decision.getRemovedFields().isEmpty()) {
            throw new FulfillmentSecurityException(
                'Insufficient field-level access for operation. Removed fields: ' +
                JSON.serialize(decision.getRemovedFields())
            );
        }
    }
}
