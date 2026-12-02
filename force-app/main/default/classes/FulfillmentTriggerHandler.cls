/**
 * Recursion-safe, bulk-safe trigger dispatch framework.
 *
 * Features
 *  - Static bypass registry (per handler) for controlled recursion and data fixes.
 *  - Configurable per-transaction loop limit (default 3) to protect against trigger cascades.
 *  - Predictable dispatch for all trigger contexts.
 */
public abstract class FulfillmentTriggerHandler {
    private static final Integer DEFAULT_MAX_LOOP_COUNT = 3;
    private static final Map<String, Integer> LOOP_COUNTS = new Map<String, Integer>();
    private static final Map<String, Integer> MAX_LOOP_COUNTS = new Map<String, Integer>();
    private static final Set<String> BYPASSED_HANDLERS = new Set<String>();

    /** Permanently bypass a handler for the rest of the transaction. */
    public static void bypass(String handlerName) {
        if (String.isNotBlank(handlerName)) {
            BYPASSED_HANDLERS.add(handlerName);
        }
    }

    /** Remove a bypass previously set with bypass(). */
    public static void clearBypass(String handlerName) {
        BYPASSED_HANDLERS.remove(handlerName);
    }

    public static void clearAllBypasses() {
        BYPASSED_HANDLERS.clear();
    }

    public static Boolean isBypassed(String handlerName) {
        return BYPASSED_HANDLERS.contains(handlerName);
    }

    /** Override the recursion guard for a specific handler. */
    public static void setMaxLoopCount(String handlerName, Integer maxLoopCount) {
        if (String.isNotBlank(handlerName) && maxLoopCount != null && maxLoopCount >= 0) {
            MAX_LOOP_COUNTS.put(handlerName, maxLoopCount);
        }
    }

    /** Test / transaction cleanup hook. */
    public static void reset() {
        LOOP_COUNTS.clear();
        MAX_LOOP_COUNTS.clear();
        BYPASSED_HANDLERS.clear();
    }

    /**
     * Entry point invoked from every trigger.
     */
    public void run() {
        if (!Trigger.isExecuting) {
            return;
        }

        String handlerName = getName();
        if (isBypassed(handlerName) || isLoopLimitReached(handlerName)) {
            return;
        }

        try {
            dispatch();
        } finally {
            releaseLoop(handlerName);
        }
    }

    private void dispatch() {
        if (Trigger.isBefore) {
            if (Trigger.isInsert) {
                beforeInsert();
            }
            if (Trigger.isUpdate) {
                beforeUpdate();
            }
            if (Trigger.isDelete) {
                beforeDelete();
            }
        } else if (Trigger.isAfter) {
            if (Trigger.isInsert) {
                afterInsert();
            }
            if (Trigger.isUpdate) {
                afterUpdate();
            }
            if (Trigger.isDelete) {
                afterDelete();
            }
            if (Trigger.isUndelete) {
                afterUndelete();
            }
        }
    }

    /** Unique handler name used by the bypass / loop registries. */
    public virtual String getName() {
        return 'FulfillmentTriggerHandler';
    }

    /**
     * Depth guard: counts how many times this handler is currently on the stack.
     * Sequential trigger firings in one transaction start from zero again, so
     * legitimate re-entrant DML (for example OrderItem rollups updating Order)
     * does not exhaust the budget. Only genuinely nested recursion is capped.
     */
    private Boolean isLoopLimitReached(String handlerName) {
        Integer currentCount = LOOP_COUNTS.containsKey(handlerName) ? LOOP_COUNTS.get(handlerName) : 0;
        Integer maxCount = MAX_LOOP_COUNTS.containsKey(handlerName) ? MAX_LOOP_COUNTS.get(handlerName) : DEFAULT_MAX_LOOP_COUNT;
        if (currentCount >= maxCount) {
            return true;
        }
        LOOP_COUNTS.put(handlerName, currentCount + 1);
        return false;
    }

    private void releaseLoop(String handlerName) {
        Integer currentCount = LOOP_COUNTS.containsKey(handlerName) ? LOOP_COUNTS.get(handlerName) : 0;
        if (currentCount <= 1) {
            LOOP_COUNTS.remove(handlerName);
        } else {
            LOOP_COUNTS.put(handlerName, currentCount - 1);
        }
    }

    public virtual void beforeInsert() {
    }

    public virtual void beforeUpdate() {
    }

    public virtual void beforeDelete() {
    }

    public virtual void afterInsert() {
    }

    public virtual void afterUpdate() {
    }

    public virtual void afterDelete() {
    }

    public virtual void afterUndelete() {
    }
}
