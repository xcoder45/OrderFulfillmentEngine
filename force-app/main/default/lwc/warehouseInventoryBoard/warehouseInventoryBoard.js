import { LightningElement, wire } from 'lwc';
import {
    publish,
    subscribe,
    unsubscribe,
    MessageContext,
    APPLICATION_SCOPE
} from 'lightning/messageService';
import FULFILLMENT_CHANNEL from '@salesforce/messageChannel/FulfillmentChannel__c';
import getWarehouseBoard from '@salesforce/apex/InventoryBoardController.getWarehouseBoard';
import restockInventory from '@salesforce/apex/InventoryBoardController.restock';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';

const SOURCE = 'warehouseInventoryBoard';
const RESTOCK_QUANTITY = 50;

export default class WarehouseInventoryBoard extends LightningElement {
    @wire(MessageContext)
    messageContext;

    warehouses = [];
    isLoading = true;
    errorMessage;
    busyItemId;
    subscription;

    connectedCallback() {
        this.loadBoard();
        this.subscribeToChannel();
    }

    disconnectedCallback() {
        this.unsubscribeFromChannel();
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
            this.loadBoard();
        }
    }

    async loadBoard() {
        this.isLoading = true;
        this.errorMessage = undefined;
        try {
            this.warehouses = await getWarehouseBoard();
        } catch (error) {
            this.errorMessage = this.reduceError(error);
        } finally {
            this.isLoading = false;
        }
    }

    handleRefresh() {
        this.loadBoard();
    }

    async handleRestock(event) {
        const itemId = event.currentTarget.dataset.id;
        if (!itemId || this.busyItemId) {
            return;
        }

        this.busyItemId = itemId;
        try {
            await restockInventory({
                inventoryItemId: itemId,
                quantity: RESTOCK_QUANTITY
            });
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Inventory restocked',
                    message: `Added ${RESTOCK_QUANTITY} units to the selected lane.`,
                    variant: 'success'
                })
            );
            await this.loadBoard();
            this.publishRefresh('INVENTORY_UPDATED');
        } catch (error) {
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Restock failed',
                    message: this.reduceError(error),
                    variant: 'error'
                })
            );
        } finally {
            this.busyItemId = undefined;
        }
    }

    publishRefresh(action) {
        publish(this.messageContext, FULFILLMENT_CHANNEL, {
            Action__c: action,
            Source__c: SOURCE
        });
    }

    reduceError(error) {
        if (error && error.body && error.body.message) {
            return error.body.message;
        }
        return error && error.message ? error.message : 'Unexpected error';
    }

    get hasWarehouses() {
        return this.warehouses && this.warehouses.length > 0;
    }

    get showEmptyState() {
        return !this.isLoading && !this.errorMessage && !this.hasWarehouses;
    }
}
