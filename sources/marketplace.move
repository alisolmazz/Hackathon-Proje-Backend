module ticket_platform::marketplace {
    use sui::sui::SUI;
    use sui::coin::{Self, Coin};
    use sui::balance::{Self, Balance}; 
    use sui::object::{Self, UID, ID};
    use sui::transfer;
    use sui::tx_context::{Self, TxContext};
    use sui::clock::{Self, Clock}; 
    use std::string::{String}; 

    // --- HATA KODLARI ---
    const EPriceTooHigh: u64 = 0;
    const EInsufficientPayment: u64 = 1;
    const ENotOwner: u64 = 2;
    const EInvalidEvent: u64 = 3;
    const EEventEnded: u64 = 4;      
    const EEventNotStarted: u64 = 5; 
    const EEventNotConfirmed: u64 = 6;
    const EEventCancelled: u64 = 7; // Etkinlik iptal edilmiş
    const EEventNotCancelled: u64 = 8; // İade için iptal şart

    // --- STRUCTS ---

    struct AdminCap has key, store { id: UID }

    struct Event has key, store {
        id: UID,
        organizer: address,
        price: u64,
        max_resale_price: u64,
        is_active: bool,
        escrow_balance: Balance<SUI>, 
        start_time: u64,              
        image_blob_id: String,        
        total_seats: u64,             
        sold_seats: u64,              
        is_confirmed: bool,
        // YENİ: İptal durumu
        is_cancelled: bool            
    }

    struct Ticket has key, store {
        id: UID,
        event_id: ID,
        seat_number: u64,             
    }

    struct Listing has key, store {
        id: UID,
        ticket: Ticket,
        seller: address,
        price: u64
    }

    // --- INIT ---
    fun init(ctx: &mut TxContext) {
        let admin_cap = AdminCap { id: object::new(ctx) };
        transfer::public_transfer(admin_cap, tx_context::sender(ctx));
    }

    // --- FONKSİYONLAR ---

    // 1. Etkinlik Oluştur
    public fun create_event(
        price: u64,
        max_resale_price: u64,
        start_time: u64,           
        image_blob_id: String,     
        total_seats: u64,
        clock: &Clock,             
        ctx: &mut TxContext
    ) {
        assert!(max_resale_price >= price, EPriceTooHigh);
        assert!(start_time > clock::timestamp_ms(clock), EEventEnded);

        let event = Event {
            id: object::new(ctx),
            organizer: tx_context::sender(ctx),
            price: price,
            max_resale_price: max_resale_price,
            is_active: true,
            escrow_balance: balance::zero(), 
            start_time: start_time,
            image_blob_id: image_blob_id,
            total_seats: total_seats,
            sold_seats: 0,
            is_confirmed: false,
            is_cancelled: false // Başlangıçta iptal yok
        };

        transfer::share_object(event);
    }

    // 2. Bilet Al
    public fun buy_ticket(
        event: &mut Event,
        payment: Coin<SUI>,
        admin_address: address,
        clock: &Clock,
        ctx: &mut TxContext
    ) {
        assert!(!event.is_cancelled, EEventCancelled); // İptalse alınamaz
        assert!(clock::timestamp_ms(clock) < event.start_time, EEventEnded);
        assert!(event.sold_seats < event.total_seats, EEventEnded);

        let value = coin::value(&payment);
        assert!(value == event.price, EInsufficientPayment);

        // %7 Admin
        let admin_fee = (value * 7) / 100;
        let admin_coin = coin::split(&mut payment, admin_fee, ctx);
        transfer::public_transfer(admin_coin, admin_address);

        // %93 Havuza
        let payment_balance = coin::into_balance(payment);
        balance::join(&mut event.escrow_balance, payment_balance);

        event.sold_seats = event.sold_seats + 1;
        let seat_num = event.sold_seats;

        let ticket = Ticket {
            id: object::new(ctx),
            event_id: object::uid_to_inner(&event.id),
            seat_number: seat_num
        };

        transfer::public_transfer(ticket, tx_context::sender(ctx));
    }

    // 3. İlana Koy
    public fun list_ticket(
        ticket: Ticket,
        price: u64,
        event: &Event,
        clock: &Clock, 
        ctx: &mut TxContext
    ) {
        assert!(!event.is_cancelled, EEventCancelled); // İptalse satılamaz
        assert!(price <= event.max_resale_price, EPriceTooHigh);
        assert!(ticket.event_id == object::uid_to_inner(&event.id), EInvalidEvent);
        assert!(clock::timestamp_ms(clock) < event.start_time, EEventEnded);

        let listing = Listing {
            id: object::new(ctx),
            ticket: ticket,
            seller: tx_context::sender(ctx),
            price: price
        };
        transfer::share_object(listing);
    }

    // 4. İkinci El Al
    public fun buy_resale_ticket(
        listing: Listing,
        payment: Coin<SUI>,
        event: &mut Event, 
        clock: &Clock,
        ctx: &mut TxContext
    ) {
        assert!(!event.is_cancelled, EEventCancelled);
        assert!(clock::timestamp_ms(clock) < event.start_time, EEventEnded);
        
        let value = coin::value(&payment);
        assert!(value == listing.price, EInsufficientPayment);

        let Listing { id, ticket, seller, price: _ } = listing;
        object::delete(id);

        let organizer_fee = (value * 7) / 100;
        let organizer_coin = coin::split(&mut payment, organizer_fee, ctx);
        
        let fee_balance = coin::into_balance(organizer_coin);
        balance::join(&mut event.escrow_balance, fee_balance);

        transfer::public_transfer(payment, seller);
        transfer::public_transfer(ticket, tx_context::sender(ctx));
    }

    // 5. Etkinlik Onayla (Kullanıcı Yapar)
    public fun confirm_event(
        event: &mut Event,
        ticket: &Ticket, 
        clock: &Clock,
        _ctx: &mut TxContext
    ) {
        assert!(!event.is_cancelled, EEventCancelled);
        assert!(ticket.event_id == object::uid_to_inner(&event.id), EInvalidEvent);
        assert!(clock::timestamp_ms(clock) >= event.start_time, EEventNotStarted);

        if (!event.is_confirmed) {
            event.is_confirmed = true;
        };
    }

    // 6. Organizatör Parayı Çeker
    public fun withdraw_funds(
        event: &mut Event,
        ctx: &mut TxContext
    ) {
        assert!(event.organizer == tx_context::sender(ctx), ENotOwner);
        assert!(event.is_confirmed, EEventNotConfirmed);
        assert!(!event.is_cancelled, EEventCancelled); // İptalse organizatör çekemez

        let total_amount = balance::value(&event.escrow_balance);
        let withdraw_coin = coin::take(&mut event.escrow_balance, total_amount, ctx);

        transfer::public_transfer(withdraw_coin, tx_context::sender(ctx));
    }

    // --- YENİ EKLENEN FONKSİYONLAR ---

    /// 7. Etkinliği İptal Et (Sadece Admin)
    /// Bu fonksiyon Admin Panelinden çağrılır.
    public fun cancel_event(
        _: &AdminCap, // Admin yetkisi şart
        event: &mut Event,
        _ctx: &mut TxContext
    ) {
        event.is_cancelled = true;
        event.is_active = false;
        // İptal edilirse onay durumu da false'a çekilir
        event.is_confirmed = false; 
    }

    /// 8. Bilet İadesi Al (Kullanıcı Çağırır)
    /// Etkinlik iptal edilmişse bileti yakar ve parayı (havuzdaki payını) verir.
    public fun get_refund(
        ticket: Ticket,
        event: &mut Event,
        ctx: &mut TxContext
    ) {
        // İptal kontrolü
        assert!(event.is_cancelled, EEventNotCancelled);
        // Bilet doğru mu?
        assert!(ticket.event_id == object::uid_to_inner(&event.id), EInvalidEvent);

        // Bileti yak (Sonsuza kadar sil)
        let Ticket { id, event_id: _, seat_number: _ } = ticket;
        object::delete(id);

        // İade Tutarı Hesaplama:
        // Admin başta %7 aldığı için havuzda bilet başına %93 var.
        // Kullanıcıya biletin ana fiyatının %93'ünü iade ediyoruz.
        // Not: Eğer havuzda yeterli para yoksa (organizatör kaçırdıysa - ki withdraw ile koruduk) hata verir.
        let refund_amount = (event.price * 93) / 100;
        
        // Havuzdan parayı çıkar
        let refund_coin = coin::take(&mut event.escrow_balance, refund_amount, ctx);

        // Parayı bileti getiren kullanıcıya gönder
        transfer::public_transfer(refund_coin, tx_context::sender(ctx));
    }
}