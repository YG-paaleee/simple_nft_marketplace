// Copyright (c) Mysten Labs, Inc.
// SPDX-License-Identifier: Apache-2.0

/// NFT Marketplace with minting, listing, and purchase functionality
module nft_marketplace::nft_marketplace {
    use sui::object;
    use sui::tx_context;
    use sui::transfer;
    use sui::event;
    use std::option;
    
    use sui::url;
    use std::string;
    use sui::coin;
    use sui::sui::SUI;
    use sui::balance;

    /// An NFT that can be minted, listed, and traded
    public struct DevNetNFT has key, store {
        id: object::UID,
        /// Name for the token
        name: string::String,
        /// Description for the token
        description: string::String,
        /// URL for the token image
        url: url::Url,
    }

    /// A listing resource that holds an NFT for sale
    public struct Listing has key {
        id: object::UID,
        /// The NFT being sold
        nft: DevNetNFT,
        /// Price in MIST (1 SUI = 1,000,000,000 MIST)
        price: u64,
        /// The seller's address
        seller: address,
    }

    /// Shared marketplace object to track all listings
    public struct Marketplace has key {
        id: object::UID,
        /// Balance to hold marketplace fees
        balance: balance::Balance<SUI>,
        /// Counter for total NFTs minted
        total_nfts_minted: u64,
        /// Counter for total sales
        total_sales: u64,
    }

    // ===== Events =====

    public struct MintNFTEvent has copy, drop {
        object_id: object::ID,
        creator: address,
        name: string::String,
    }

    public struct ListNFTEvent has copy, drop {
        listing_id: object::ID,
        nft_id: object::ID,
        seller: address,
        price: u64,
    }

    public struct DelistNFTEvent has copy, drop {
        listing_id: object::ID,
        nft_id: object::ID,
        seller: address,
    }

    public struct PurchaseNFTEvent has copy, drop {
        listing_id: object::ID,
        nft_id: object::ID,
        buyer: address,
        seller: address,
        price: u64,
    }

    public struct MarketplaceInitialized has copy, drop {
        marketplace_id: object::ID,
    }

    // ===== Errors =====

    const EInvalidPrice: u64 = 0;
    const EInsufficientPayment: u64 = 1;
    const ENotSeller: u64 = 2;

    // ===== Initialization =====

    /// Initialize the marketplace (call once during deployment)
    fun init(ctx: &mut tx_context::TxContext) {
        let marketplace = Marketplace {
            id: object::new(ctx),
            balance: balance::zero(),
            total_nfts_minted: 0,
            total_sales: 0,
        };
        
        event::emit(MarketplaceInitialized {
            marketplace_id: object::uid_to_inner(&marketplace.id),
        });
        
        transfer::share_object(marketplace);
    }

    // ===== Entry Functions for External Interaction =====

    /// Mint a new NFT and transfer to sender
    entry fun mint_to_sender(
        name: vector<u8>,
        description: vector<u8>,
        url: vector<u8>,
        marketplace: &mut Marketplace,
        ctx: &mut tx_context::TxContext
    ) {
        let sender = tx_context::sender(ctx);
        let nft = DevNetNFT {
            id: object::new(ctx),
            name: string::utf8(name),
            description: string::utf8(description),
            url: url::new_unsafe_from_bytes(url)
        };
        
        // Increment mint counter
        marketplace.total_nfts_minted = marketplace.total_nfts_minted + 1;
        
        event::emit(MintNFTEvent {
            object_id: object::uid_to_inner(&nft.id),
            creator: sender,
            name: nft.name,
        });
        
        transfer::public_transfer(nft, sender);
    }

    /// Update NFT description
    entry fun update_nft_description(
        nft: &mut DevNetNFT,
        new_description: vector<u8>,
    ) {
        nft.description = string::utf8(new_description)
    }

    /// Burn an NFT
    entry fun burn_nft(
        nft: DevNetNFT,
        _marketplace: &mut Marketplace,
    ) {
        let DevNetNFT { id, name: _, description: _, url: _ } = nft;
        object::delete(id);
    }

    /// List an NFT for sale
    entry fun list_nft_for_sale(
        nft: DevNetNFT,
        price: u64,
        ctx: &mut tx_context::TxContext
    ) {
        assert!(price > 0, EInvalidPrice);
        
        let nft_id = object::id(&nft);
        let seller = tx_context::sender(ctx);
        
        let listing = Listing {
            id: object::new(ctx),
            nft,
            price,
            seller,
        };
        
        let listing_id = object::id(&listing);
        
        event::emit(ListNFTEvent {
            listing_id,
            nft_id,
            seller,
            price,
        });
        
        // Share the listing so anyone can purchase it
        transfer::share_object(listing);
    }

    /// Purchase a listed NFT
    entry fun buy_nft(
        listing: Listing,
        mut payment: coin::Coin<SUI>,
        marketplace: &mut Marketplace,
        ctx: &mut tx_context::TxContext
    ) {
        let Listing {
            id: listing_id,
            nft,
            price,
            seller,
        } = listing;
        
        let nft_id = object::id(&nft);
        let payment_value = coin::value(&payment);
        assert!(payment_value >= price, EInsufficientPayment);
        
        let buyer = tx_context::sender(ctx);
        
        // Calculate marketplace fee (2% fee)
        let fee_amount = price * 2 / 100;
        let seller_amount = price - fee_amount;
        
        // Split payment
        let fee_coin = coin::split(&mut payment, fee_amount, ctx);
        let seller_coin = coin::split(&mut payment, seller_amount, ctx);
        
        // Add fee to marketplace balance
        balance::join(&mut marketplace.balance, coin::into_balance(fee_coin));
        
        // Transfer payment to seller
        transfer::public_transfer(seller_coin, seller);
        
        // Transfer NFT to buyer
        transfer::public_transfer(nft, buyer);
        
        // Return excess payment to buyer
        if (coin::value(&payment) > 0) {
            transfer::public_transfer(payment, buyer);
        } else {
            coin::destroy_zero(payment);
        };
        
        // Increment sales counter
        marketplace.total_sales = marketplace.total_sales + 1;
        
        event::emit(PurchaseNFTEvent {
            listing_id: object::uid_to_inner(&listing_id),
            nft_id,
            buyer,
            seller,
            price,
        });
        
        object::delete(listing_id);
    }

    /// Delist an NFT - FIXED: Returns NFT to seller (removed mut from ctx)
    entry fun cancel_listing(
        listing: Listing,
        _ctx: &tx_context::TxContext  // Changed to immutable reference
    ) {
        let sender = tx_context::sender(_ctx);
        assert!(sender == listing.seller, ENotSeller);
        
        let Listing {
            id: listing_id,
            nft,
            price: _,
            seller,
        } = listing;
        
        let nft_id = object::id(&nft);
        
        event::emit(DelistNFTEvent {
            listing_id: object::uid_to_inner(&listing_id),
            nft_id,
            seller,
        });
        
        // Return NFT to the seller
        transfer::public_transfer(nft, seller);
        
        object::delete(listing_id);
    }

    // ===== Public Functions for Composability =====

    /// Mint a new NFT and return it
    public fun mint(
        name: vector<u8>,
        description: vector<u8>,
        url: vector<u8>,
        ctx: &mut tx_context::TxContext
    ): DevNetNFT {
        DevNetNFT {
            id: object::new(ctx),
            name: string::utf8(name),
            description: string::utf8(description),
            url: url::new_unsafe_from_bytes(url)
        }
    }

    /// Update the description of an NFT
    public fun update_description(
        nft: &mut DevNetNFT,
        new_description: vector<u8>,
    ) {
        nft.description = string::utf8(new_description)
    }

    /// Burn an NFT permanently
    public fun burn(nft: DevNetNFT) {
        let DevNetNFT { id, name: _, description: _, url: _ } = nft;
        object::delete(id)
    }

    /// List an NFT for sale at a specified price
    public fun list_nft(
        nft: DevNetNFT,
        price: u64,
        ctx: &mut tx_context::TxContext
    ) {
        assert!(price > 0, EInvalidPrice);
        
        let nft_id = object::id(&nft);
        let seller = tx_context::sender(ctx);
        
        let listing = Listing {
            id: object::new(ctx),
            nft,
            price,
            seller,
        };
        
        let listing_id = object::id(&listing);
        
        event::emit(ListNFTEvent {
            listing_id,
            nft_id,
            seller,
            price,
        });
        
        transfer::share_object(listing);
    }

    /// Purchase a listed NFT - returns excess payment if any
    public fun purchase_nft(
        listing: Listing,
        mut payment: coin::Coin<SUI>,
        marketplace: &mut Marketplace,
        ctx: &mut tx_context::TxContext
    ): option::Option<coin::Coin<SUI>> {
        let Listing {
            id: listing_id,
            nft,
            price,
            seller,
        } = listing;
        
        let nft_id = object::id(&nft);
        let payment_value = coin::value(&payment);
        assert!(payment_value >= price, EInsufficientPayment);
        
        let buyer = tx_context::sender(ctx);
        
        let fee_amount = price * 2 / 100;
        let seller_amount = price - fee_amount;
        
        let fee_coin = coin::split(&mut payment, fee_amount, ctx);
        let seller_coin = coin::split(&mut payment, seller_amount, ctx);
        
        balance::join(&mut marketplace.balance, coin::into_balance(fee_coin));
        transfer::public_transfer(seller_coin, seller);
        
        // Transfer NFT to buyer
        transfer::public_transfer(nft, buyer);
        
        // Increment sales counter
        marketplace.total_sales = marketplace.total_sales + 1;
        
        event::emit(PurchaseNFTEvent {
            listing_id: object::uid_to_inner(&listing_id),
            nft_id,
            buyer,
            seller,
            price,
        });
        
        object::delete(listing_id);
        
        if (coin::value(&payment) > 0) {
            option::some(payment)
        } else {
            coin::destroy_zero(payment);
            option::none()
        }
    }

    /// Delist an NFT - FIXED: Returns NFT to seller (removed mut from ctx)
    public fun delist_nft(
        listing: Listing,
        _ctx: &tx_context::TxContext  // Changed to immutable reference
    ) {
        let sender = tx_context::sender(_ctx);
        assert!(sender == listing.seller, ENotSeller);
        
        let Listing {
            id: listing_id,
            nft,
            price: _,
            seller,
        } = listing;
        
        let nft_id = object::id(&nft);
        
        event::emit(DelistNFTEvent {
            listing_id: object::uid_to_inner(&listing_id),
            nft_id,
            seller,
        });
        
        // Return NFT to the seller
        transfer::public_transfer(nft, seller);
        
        object::delete(listing_id);
    }

    // ===== Getter Functions (View Functions) =====

    /// Get the NFT's name
    public fun name(nft: &DevNetNFT): &string::String {
        &nft.name
    }

    /// Get the NFT's description
    public fun description(nft: &DevNetNFT): &string::String {
        &nft.description
    }

    /// Get the NFT's URL
    public fun url(nft: &DevNetNFT): &url::Url {
        &nft.url
    }

    /// Get the NFT's ID
    public fun nft_id(nft: &DevNetNFT): object::ID {
        object::id(nft)
    }

    /// Get listing price
    public fun listing_price(listing: &Listing): u64 {
        listing.price
    }

    /// Get listing seller
    public fun listing_seller(listing: &Listing): address {
        listing.seller
    }

    /// Get listing NFT
    public fun listing_nft(listing: &Listing): &DevNetNFT {
        &listing.nft
    }

    /// Get listing NFT ID
    public fun listing_nft_id(listing: &Listing): object::ID {
        object::id(&listing.nft)
    }

    /// Get listing ID
    public fun listing_id(listing: &Listing): object::ID {
        object::id(listing)
    }

    /// Get marketplace balance
    public fun marketplace_balance(marketplace: &Marketplace): u64 {
        balance::value(&marketplace.balance)
    }

    /// Get total NFTs minted
    public fun total_nfts_minted(marketplace: &Marketplace): u64 {
        marketplace.total_nfts_minted
    }

    /// Get total sales count
    public fun total_sales(marketplace: &Marketplace): u64 {
        marketplace.total_sales
    }

    // ===== Admin Functions =====

    /// Withdraw marketplace fees
    entry fun withdraw_marketplace_fees(
        marketplace: &mut Marketplace,
        amount: u64,
        recipient: address,
        ctx: &mut tx_context::TxContext
    ) {
        let withdrawn = coin::take(&mut marketplace.balance, amount, ctx);
        transfer::public_transfer(withdrawn, recipient);
    }

    /// Withdraw all marketplace fees
    entry fun withdraw_all_fees(
        marketplace: &mut Marketplace,
        recipient: address,
        ctx: &mut tx_context::TxContext
    ) {
        let balance_value = balance::value(&marketplace.balance);
        if (balance_value > 0) {
            let withdrawn = coin::take(&mut marketplace.balance, balance_value, ctx);
            transfer::public_transfer(withdrawn, recipient);
        };
    }

    // ===== Utility Functions =====

    /// Transfer NFT to another address
    entry fun transfer_nft(
        nft: DevNetNFT,
        recipient: address,
    ) {
        transfer::public_transfer(nft, recipient);
    }

    /// Get marketplace stats
    entry fun get_marketplace_stats(
        marketplace: &Marketplace,
    ): (u64, u64, u64) {
        (
            marketplace.total_nfts_minted,
            marketplace.total_sales,
            balance::value(&marketplace.balance)
        )
    }
}