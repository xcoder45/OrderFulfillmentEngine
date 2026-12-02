# Order Fulfillment Engine

Production-grade, event-driven order and inventory management engine for Salesforce.
It reserves stock safely under concurrency, backorders atomically, ships and cancels
through platform events, and gives operations teams a real-time fulfillment hub built
with Lightning Web Components.

- **Org alias:** `SyncDevOrg`
- **Source API version:** `66.0`
- **Apex tests:** 78 fulfillment tests, 107 local tests in the shared org, 0 failures
- **Coverage:** 95% test-run coverage, 94% org-wide coverage
- **Status:** 78/78 metadata components deploy cleanly

---

## Architecture

```
                         Order_Fulfillment_Event__e
  +-------------------+   (RESERVE / SHIP / CANCEL)   +----------------------------+
  | Order / OrderItem | ----------------------------> | OrderFulfillmentEvent      |
  | Apex triggers     |                               | TriggerHandler             |
  | (Fulfillment      |                               +-------------+--------------+
  |  TriggerHandler)  |                                             |
  +---------+---------+                                             v
            |                                     +----------------------------------+
            |  Pending / Activated transition     | OrderFulfillmentEventHandler     |
            +-----------------------------------> |  SHIP  -> consumes reserved      |
                                                  |  CANCEL-> releases reserved      |
                                                  +----+----------------------+------+
                                                       |                      |
                                                       v                      v
                                        +------------------------+   +-------------------+
                                        | InventoryReservation   |   | Fulfillment_Audit |
                                        | Service                |   | (append-only)     |
                                        |  - SOQL FOR UPDATE     |   +-------------------+
                                        |  - region + Global     |
                                        |  - priority ASC        |
                                        |  - all-or-nothing      |
                                        +-----+------------+-----+
                                              |            |
                                              v            v
                                  +------------------+  +--------------------+
                                  | Inventory_Item   |  | Low_Stock_Alert__e |
                                  | available/reserved| | (when threshold    |
                                  +------------------+  |  is crossed)       |
                                                        +---------+----------+
                                                                  |
                                                                  v
                                                        +----------------------+
                                                        | LowStockAlert        |
                                                        | TriggerHandler       |
                                                        | -> audit timeline   |
                                                        +----------------------+

  Lightning layer
  +-----------------------------+       Lightning Message Service      +-----------------------------+
  | warehouseInventoryBoard     | <============ FulfillmentChannel ====> | orderFulfillmentConsole     |
  | cards, stock bars, restock  |                                        | KPIs, queues, audit, ship/  |
  | +50, low-stock badges       |                                        | cancel actions              |
  +-----------------------------+                                        +-----------------------------+
```

### Why it is safe

- **Row locking:** candidate inventory lanes are read with `FOR UPDATE`, then sorted
  in Apex (SOQL forbids `ORDER BY` with `FOR UPDATE`) by region match, warehouse
  `Priority__c` ascending, then name.
- **All-or-nothing allocation:** an order is reserved only when a single eligible
  warehouse (order region or `Global` fallback) can satisfy every line item. Partial
  allocations are impossible; if no warehouse qualifies, the order is backordered
  with zero inventory changes.
- **Bulkified:** one lock query, one update per object type, one event publish per
  transaction.
- **Idempotent:** re-reserving a `Reserved` order is a no-op; event actions ignore
  orders that are already in a terminal state.
- **Recursion-safe:** a shared `FulfillmentTriggerHandler` base class provides a
  static bypass registry and a depth-based loop guard. Sequential trigger firings
  (for example the standard OrderItem rollup updating `Order.TotalAmount`) do not
  exhaust the guard; only nested recursion is capped.

---

## Data model

### `Warehouse__c`

| Field | Type | Notes |
| --- | --- | --- |
| `Code__c` | Text(20) | Required, unique, external ID |
| `Region__c` | Picklist | North, South, East, West, Global |
| `Is_Active__c` | Checkbox | Default `true`; inactive warehouses are never candidates |
| `Priority__c` | Number(3,0) | Lower number wins within the same region |

### `Inventory_Item__c`

| Field | Type | Notes |
| --- | --- | --- |
| `Warehouse__c` | Master-Detail(`Warehouse__c`) | Sharing controlled by parent |
| `Product__c` | Lookup(`Product2`) | Stock lane product |
| `Composite_Key__c` | Text(255) | Required, unique, external ID: `warehouseKey\|sku` |
| `Available_Quantity__c` | Number(18,2) | Required |
| `Reserved_Quantity__c` | Number(18,2) | Held for reserved orders |
| `Reorder_Threshold__c` | Number(18,2) | Default `10`; crossing it publishes an alert |

### `Fulfillment_Audit__c`

Append-only timeline. The permission set grants read/create but **not** edit/delete,
so audit history cannot be rewritten.

| Field | Type | Notes |
| --- | --- | --- |
| `Order__c` | Lookup(`Order`) | Related order |
| `Warehouse__c` | Lookup(`Warehouse__c`) | Related warehouse |
| `Event_Type__c` | Picklist | `Inventory_Reserved`, `Backorder_Created`, `Shipped`, `Released`, `Low_Stock_Alert` |
| `Details__c` | Long Text Area | Human-readable explanation |
| `Processed_At__c` | DateTime | Defaulted by `FulfillmentAuditService` |

### Order extensions

| Field | Type | Values |
| --- | --- | --- |
| `Fulfillment_Status__c` | Picklist | Pending, Reserved, Backordered, Picking, Shipped, Delivered, Cancelled |
| `Assigned_Warehouse__c` | Lookup(`Warehouse__c`) | Winning warehouse |
| `Region__c` | Picklist | North, South, East, West, Global |
| `Backorder_Reason__c` | Text(255) | Populated when allocation fails |
| `External_Id__c` | Text(80), unique external ID | Idempotent integrations and seeding |

### OrderItem extension

| Field | Type | Values |
| --- | --- | --- |
| `Reservation_Status__c` | Picklist (default `Pending`) | Pending, Reserved, Backordered, Fulfilled |

### Platform events

| Event | Fields |
| --- | --- |
| `Order_Fulfillment_Event__e` | `Order_Id__c`, `Warehouse_Id__c`, `Action__c` (`RESERVE`/`SHIP`/`CANCEL`), `Correlation_Id__c` |
| `Low_Stock_Alert__e` | `Inventory_Item_Id__c`, `Warehouse_Code__c`, `Product_Name__c`, `Remaining_Qty__c` |

### Custom metadata

`Fulfillment_Setting.Default`:

| Field | Default | Purpose |
| --- | --- | --- |
| `Backorder_Batch_Size__c` | 50 | Batch size used by `BackorderReallocationScheduler` |
| `Low_Stock_Alerts_Enabled__c` | true | Kill switch for low-stock event publishing |

---

## Fulfillment flows

### RESERVE

1. `OrderTrigger` fires when `Fulfillment_Status__c` becomes `Pending` or the standard
   `Status` becomes `Activated`.
2. `InventoryReservationService.reserveOrders()` locks candidate lanes, selects the
   best warehouse, decrements `Available_Quantity__c`, increments
   `Reserved_Quantity__c`, marks lines `Reserved`, and sets the order to `Reserved`
   with `Assigned_Warehouse__c`.
3. If no single warehouse can satisfy every line, the order and its lines become
   `Backordered`, `Backorder_Reason__c` is set, and inventory is untouched.
4. Crossing `Reorder_Threshold__c` publishes `Low_Stock_Alert__e`, which the
   subscriber turns into a `Low_Stock_Alert` audit row.

### SHIP

`SHIP` decrements `Reserved_Quantity__c` by the shipped quantity, marks the order
`Shipped`, marks lines `Fulfilled`, and writes a `Shipped` audit entry. Shipping
does **not** return stock to available; the goods have left the warehouse.

### CANCEL

`CANCEL` increments `Available_Quantity__c`, decrements `Reserved_Quantity__c`,
returns lines to `Pending`, clears `Assigned_Warehouse__c`, marks the order
`Cancelled`, and writes a `Released` audit entry. Cancellation wins over a
simultaneous shipment event for the same order.

### Backorder reallocation

`BackorderReallocationBatch` queries orders that are still `Backordered` in
`USER_MODE`, then re-runs the reservation service chunk by chunk. A restock can
therefore promote a backorder to `Reserved` without overselling.
`BackorderReallocationScheduler` runs it hourly (`0 0 * * * ?`) and reads its batch
size from custom metadata.

---

## Repository layout

```
force-app/main/default/
  applications/Order_Fulfillment_Hub.app-meta.xml
  classes/
    FulfillmentTriggerHandler.cls        # bypass registry + depth guard
    OrderTriggerHandler.cls
    OrderItemTriggerHandler.cls
    OrderFulfillmentEventTriggerHandler.cls
    LowStockAlertTriggerHandler.cls
    InventoryReservationService.cls
    OrderFulfillmentEventHandler.cls
    FulfillmentAuditService.cls
    FulfillmentSecurity.cls
    InventoryBoardController.cls
    OrderConsoleController.cls
    BackorderReallocationBatch.cls
    BackorderReallocationScheduler.cls
    *Test.cls
  customMetadata/Fulfillment_Setting.Default.md-meta.xml
  flexipages/Order_Fulfillment_Hub.flexipage-meta.xml
  lwc/warehouseInventoryBoard/
  lwc/orderFulfillmentConsole/
  messageChannels/FulfillmentChannel.messageChannel-meta.xml
  objects/…
  permissionsets/Fulfillment_Operations_Admin.permissionset-meta.xml
  tabs/…
  triggers/…
scripts/apex/seedFulfillmentData.apex
scripts/apex/unscheduleFulfillmentJobs.apex
.github/workflows/ci.yml
```

---

## Deploy

Prerequisites: Salesforce CLI, an authorized org alias, and a deploy user with
**Customize Application** and **Modify All Data**.

```bash
# full deploy with all local tests
sf project deploy start \
  --target-org SyncDevOrg \
  --test-level RunLocalTests \
  --wait 120

# or a faster metadata-only deploy while iterating
sf project deploy start --target-org SyncDevOrg --test-level NoTestRun --wait 30
```

Assign the permission set to the running user (required before seeding or using the
LWCs, because the engine enforces `USER_MODE` field-level security):

```bash
sf org assign permset --name Fulfillment_Operations_Admin --target-org SyncDevOrg
```

> **Note:** Apex in API 66.0 keeps system mode by default; this project opts in to
> `WITH USER_MODE` / `AccessLevel.USER_MODE` explicitly for every query and DML path
> in the service, controllers, and event subscribers.

Open the hub:

```bash
sf org open --target-org SyncDevOrg --path /lightning/app/c__Order_Fulfillment_Hub
```

---

## Seed demo data

```bash
sf apex run --file scripts/apex/seedFulfillmentData.apex --target-org SyncDevOrg
```

The script is idempotent:

- Warehouses are upserted on `Code__c`.
- Products are matched on `StockKeepingUnit`.
- Pricebook entries are matched on pricebook + product.
- Inventory lanes are created only when `Composite_Key__c` is missing, so live
  reservations are never reset.
- Seed orders are inserted only when their `External_Id__c` is missing; existing
  orders are left alone.
- The hourly scheduler job is aborted and re-created, so it never duplicates.

Seed contents:

| Item | Value |
| --- | --- |
| Warehouses | `WH-NORTH` (North, priority 1), `WH-SOUTH` (South, priority 1), `WH-GLOBAL` (Global, priority 2) |
| Products | `FUL-ALPHA`, `FUL-BRAVO`, `FUL-CHARLIE`, `FUL-DELTA` |
| Inventory lanes | 12 (`4 products × 3 warehouses`) |
| Orders | 10 (`SEED-ORD-01` … `SEED-ORD-10`) |
| Expected outcome | 6 `Reserved`, 4 `Backordered` |

Remove the scheduled job without touching data:

```bash
sf apex run --file scripts/apex/unscheduleFulfillmentJobs.apex --target-org SyncDevOrg
```

---

## Tests and coverage

```bash
sf apex run test \
  --target-org SyncDevOrg \
  --test-level RunLocalTests \
  --code-coverage \
  --result-format human \
  --wait 120
```

Latest run:

| Metric | Value |
| --- | --- |
| Fulfillment test methods | 78 |
| Local test methods (shared org) | 107 |
| Failures | 0 |
| Test-run coverage | 95% |
| Org-wide coverage | 94% |

Coverage highlights:

| Class | Coverage |
| --- | --- |
| `InventoryReservationService` | 96% |
| `OrderFulfillmentEventHandler` | 93% |
| `InventoryBoardController` | 97% |
| `OrderConsoleController` | 100% |
| `OrderTriggerHandler` | 100% |
| `BackorderReallocationScheduler` | 100% |
| `FulfillmentAuditService` | 100% |

The test suite covers multi-warehouse fallback, priority ordering, inactive and
out-of-region warehouses, bulk reservation, backorders without partial writes,
low-stock publishing (enabled and disabled), RESERVE/SHIP/CANCEL event delivery via
`Test.getEventBus().deliver()`, cancellation precedence, batch reallocation,
scheduler creation/abort, both LWC controllers, and USER_MODE security enforcement.

---

## Lightning hub

Launch **Order Fulfillment Hub** from the App Launcher. It contains:

**`warehouseInventoryBoard`**

- Warehouse cards with region, priority, total available units, and low-stock counts
- Per-lane stock progress bars (green/success, amber/warning)
- Low-stock badges when available quantity is at or below threshold
- **Restock +50** action with server-side validation (`FOR UPDATE`, max 5000)

**`orderFulfillmentConsole`**

- KPI tiles for Reserved, Backordered, and Shipped orders
- Filterable active queue (All, Pending, Reserved, Backordered, Picking, plus
  historical statuses)
- Audit timeline for the selected order
- **Ship** and **Cancel** actions that publish `Order_Fulfillment_Event__e`

Both components share the `FulfillmentChannel` Lightning Message Service channel, so
a restock on the inventory board refreshes the order console and vice versa.

---

## Security model

- Every service/controller class is `with sharing`.
- SOQL uses `WITH USER_MODE`; dynamic queries use `Database.queryWithBinds(..., AccessLevel.USER_MODE)`.
- DML goes through `Security.stripInaccessible()` and `AccessLevel.USER_MODE`.
- `FulfillmentSecurityException` blocks operations that would silently drop fields.
- `Fulfillment_Operations_Admin` grants:
  - Read/create/edit on Warehouse, Inventory Item, Order, OrderItem
  - Read/create but **no edit/delete** on `Fulfillment_Audit__c` (immutable timeline)
  - Access to every Fulfillment Apex class and the hub app/tabs
- Required fields (`Code__c`, `Composite_Key__c`, `Available_Quantity__c`, the
  master-detail `Warehouse__c`) are intentionally omitted from the permission set:
  Salesforce always grants access to required fields and rejects field permissions
  for them at deploy time.

---

## CI

`.github/workflows/ci.yml` runs on pushes to `main`, pull requests, and manual
dispatch:

1. Installs Node.js 20 and the Salesforce CLI.
2. Authenticates with the `SFDX_AUTH_URL` repository secret.
3. Deploys the project with `--test-level RunLocalTests` (this also gates on the
   75% platform coverage requirement).
4. Assigns `Fulfillment_Operations_Admin` idempotently (`|| true`).
5. Runs the tests again with coverage reporting.

Configure the secret once:

```bash
sf org display --target-org SyncDevOrg --verbose --json   # copy sfdxAuthUrl
gh secret set SFDX_AUTH_URL --body "<sfdxAuthUrl>"
```

---

## Troubleshooting

| Symptom | Cause | Fix |
| --- | --- | --- |
| `No such column 'Region__c'` / field invisible in SOQL or Apex | Metadata-deployed custom fields have no field-level security | Assign `Fulfillment_Operations_Admin` (or grant FLS) |
| `Insufficient field-level access … Removed fields` | Running user lacks FLS on a field the service writes | Assign the permission set to that user |
| `You cannot deploy to a required field` | Permission set references a required field | Remove that `<fieldPermissions>` entry; required fields are always accessible |
| `FOR UPDATE` + `ORDER BY` compile error | SOQL restriction | Query with `FOR UPDATE`, sort candidates in Apex |
| Orders stay `Pending` after `update` | Trigger handler bypassed or loop guard exhausted | Check `FulfillmentTriggerHandler` state; the depth guard resets on each top-level firing |
| Seed orders do not reserve | Seed user lacks FLS | `sf org assign permset -n Fulfillment_Operations_Admin -o SyncDevOrg` |

---

## License

Internal demo/reference implementation. Adapt freely within your org.
