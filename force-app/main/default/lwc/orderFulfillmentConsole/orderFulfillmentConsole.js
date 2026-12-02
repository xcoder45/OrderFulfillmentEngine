import { LightningElement, wire } from 'lwc';
import {
    publish,
    subscribe,
    unsubscribe,
    MessageContext,
    APPLICATION_SCOPE
} from 'lightning/messageService';
import FULFILLMENT_CHANNEL from '@salesforce/messageChannel/FulfillmentChannel__c';
import getKpis from '@salesforce/apex/OrderConsoleController.getKpis';
import getActiveOrders from '@salesforce/apex/OrderConsoleController.getActiveOrders';
import getAuditTimeline from '@salesforce/apex/OrderConsoleController.getAuditTimeline';
import shipOrder from '@salesforce/apex/OrderConsoleController.shipOrder';
import cancelOrder from '@salesforce/apex/OrderConsoleController.cancelOrder';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';

const SOURCE = 'orderFulfillmentConsole';
const REFRESH_DELAY_MS = 2000;

const FILTER_OPTIONS = [
    { label: 'Active orders', value: 'All' },
    { label: 'Pending', value: 'Pending' },
    { label: 'Reserved', value: 'Reserved' },
    { label: 'Backordered', value: 'Backordered' },
    { label: 'Picking', value: 'Picking' },
    { label: 'Shipped', value: 'Shipped' },
    { label: 'Delivered', value: 'Delivered' },
    { label: 'Cancelled', value: 'Cancelled' }
];

const ORDER_COLUMNS = [
    { label: 'Order', fieldName: 'orderNumber', type: 'text' },
    { label: 'Account', fieldName: 'accountName', type: 'text' },
    { label: 'Fulfillment', fieldName: 'fulfillmentStatus', type: 'text' },
    { label: 'Region', fieldName: 'region', type: 'text' },
    { label: 'Warehouse', fieldName: 'warehouseName', type: 'text' },
    {
        label: 'Backorder reason',
        fieldName: 'backorderReason',
        type: 'text',
        wrapText: true
    },
    {
        type: 'button',
        typeAttributes: { label: 'Ship', name: 'ship', variant: 'success' },
        initialWidth: 90
    },
    {
        type: 'button',
        typeAttributes: { label: 'Cancel', name: 'cancel', variant: 'destructive' },
        initialWidth: 100
    }
];

export default class OrderFulfillmentConsole extends LightningElement {
    @wire(MessageContext)
    messageContext;

    kpis = { reserved: 0, backordered: 0, shipped: 0 };
    orders = [];
    audits = [];
    statusFilter = 'All';
    isLoading = true;
    isActionBusy = false;
    errorMessage;
    subscription;
    refreshTimer;

    filterOptions = FILTER_OPTIONS;
    columns = ORDER_COLUMNS;

    connectedCallback() {
        this.subscribeToChannel();
        this.refreshAll();
    }

    disconnectedCallback() {
        this.unsubscribeFromChannel();
        if (this.refreshTimer) {
            window.clearTimeout(this.refreshTimer);
        }
    }

    subscribeToChannel() {
        if (this.subscription) {
            return;
        }
        this.subscription = subscribe(
            this.messageContext,
            FULFILLMENT_CHANNEL,
            (message) => this.handleMessage(message),
            { scope: APPLICATION_SCOPE }
        );
    }

    unsubscribeFromChannel() {
        if (this.subscription) {
            unsubscribe(this.subscription);
            this.subscription = undefined;
        }
    }

    handleMessage(message) {
        if (message && message.Source__c !== SOURCE) {
            this.refreshAll();
        }
    }

    async refreshAll() {
        this.isLoading = true;
        this.errorMessage = undefined;
        try {
            const [kpis, orders, audits] = await Promise.all([
                getKpis(),
                getActiveOrders({ statusFilter: this.statusFilter }),
                getAuditTimeline({ orderId: null })
            ]);
            this.kpis = kpis;
            this.orders = orders;
            this.audits = audits;
        } catch (error) {
            this.errorMessage = this.reduceError(error);
        } finally {
            this.isLoading = false;
        }
    }

    handleRefresh() {
        this.refreshAll();
    }

    handleFilterChange(event) {
        this.statusFilter = event.detail.value;
        this.loadOrders();
    }

    async loadOrders() {
        try {
            this.orders = await getActiveOrders({ statusFilter: this.statusFilter });
        } catch (error) {
            this.errorMessage = this.reduceError(error);
        }
    }

    async loadKpis() {
        try {
            this.kpis = await getKpis();
        } catch (error) {
            this.errorMessage = this.reduceError(error);
        }
    }

    async loadAudits() {
        try {
            this.audits = await getAuditTimeline({ orderId: null });
        } catch (error) {
            this.errorMessage = this.reduceError(error);
        }
    }

    async handleRowAction(event) {
        const actionName = event.detail.action.name;
        const orderId = event.detail.row.id;

        if (this.isActionBusy) {
            return;
        }

        if (actionName === 'ship') {
            await this.executeAction('shipOrder', orderId, 'Ship request submitted');
        } else if (actionName === 'cancel') {
            await this.executeAction('cancelOrder', orderId, 'Cancellation submitted');
        }
    }

    async executeAction(action, orderId, successMessage) {
        this.isActionBusy = true;
        try {
            const correlationId =
                action === 'shipOrder'
                    ? await shipOrder({ orderId })
                    : await cancelOrder({ orderId });

            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Event published',
                    message: `${successMessage}. Correlation: ${correlationId}`,
                    variant: 'success'
                })
            );

            this.publishRefresh(action === 'shipOrder' ? 'SHIP_REQUESTED' : 'CANCEL_REQUESTED', orderId);
            await this.loadKpis();
            await this.loadOrders();
            this.scheduleRefresh();
        } catch (error) {
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Action failed',
                    message: this.reduceError(error),
                    variant: 'error'
                })
            );
        } finally {
            this.isActionBusy = false;
        }
    }

    scheduleRefresh() {
        if (this.refreshTimer) {
            window.clearTimeout(this.refreshTimer);
        }
        // Platform events are processed asynchronously after commit.
        this.refreshTimer = window.setTimeout(async () => {
            await this.loadKpis();
            await this.loadOrders();
            await this.loadAudits();
        }, REFRESH_DELAY_MS);
    }

    publishRefresh(action, orderId) {
        publish(this.messageContext, FULFILLMENT_CHANNEL, {
            Action__c: action,
            Source__c: SOURCE,
            Order_Id__c: orderId || null
        });
    }

    reduceError(error) {
        if (error && error.body && error.body.message) {
            return error.body.message;
        }
        return error && error.message ? error.message : 'Unexpected error';
    }

    get kpiCards() {
        return [
            {
                label: 'Reserved',
                value: this.kpis.reserved || 0,
                iconName: 'standard:orders',
                cssClass: 'kpi-card kpi-card_reserved'
            },
            {
                label: 'Backordered',
                value: this.kpis.backordered || 0,
                iconName: 'standard:warning',
                cssClass: 'kpi-card kpi-card_backordered'
            },
            {
                label: 'Shipped',
                value: this.kpis.shipped || 0,
                iconName: 'standard:shipment',
                cssClass: 'kpi-card kpi-card_shipped'
            }
        ];
    }

    get auditItems() {
        return (this.audits || []).map((audit) => ({
            ...audit,
            eventLabel: (audit.eventType || 'Event').replace(/_/g, ' '),
            formattedTime: audit.processedAt ? new Date(audit.processedAt).toLocaleString() : '',
            iconName: this.iconForEvent(audit.eventType),
            badgeClass: this.badgeClassForEvent(audit.eventType)
        }));
    }

    get hasAudits() {
        return this.audits && this.audits.length > 0;
    }

    iconForEvent(eventType) {
        if (eventType === 'Shipped') {
            return 'utility:shipment';
        }
        if (eventType === 'Backorder_Created') {
            return 'utility:warning';
        }
        if (eventType === 'Low_Stock_Alert') {
            return 'utility:thunder';
        }
        if (eventType === 'Released') {
            return 'utility:undo';
        }
        return 'utility:check';
    }

    badgeClassForEvent(eventType) {
        if (eventType === 'Backorder_Created' || eventType === 'Low_Stock_Alert') {
            return 'slds-badge slds-badge_warning';
        }
        if (eventType === 'Shipped') {
            return 'slds-badge slds-badge_success';
        }
        return 'slds-badge';
    }
}
