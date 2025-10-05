;; Multi-Signature Escrow with AI Dispute Resolution
;; A decentralized escrow system with multi-sig approval and AI-powered dispute resolution

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-invalid-status (err u103))
(define-constant err-insufficient-funds (err u104))
(define-constant err-already-signed (err u105))
(define-constant err-not-enough-signatures (err u106))
(define-constant err-dispute-exists (err u107))
(define-constant err-no-dispute (err u108))
(define-constant err-invalid-amount (err u109))
(define-constant err-expired (err u110))
(define-constant err-not-expired (err u111))

;; Escrow Status
(define-constant status-pending u1)
(define-constant status-active u2)
(define-constant status-completed u3)
(define-constant status-disputed u4)
(define-constant status-resolved u5)
(define-constant status-cancelled u6)

;; Data Variables
(define-data-var escrow-nonce uint u0)
(define-data-var ai-oracle principal contract-owner)
(define-data-var platform-fee-percentage uint u200) ;; 2% (200 basis points)

;; Data Maps
(define-map escrows
    uint
    {
        buyer: principal,
        seller: principal,
        arbiter: principal,
        amount: uint,
        status: uint,
        required-signatures: uint,
        buyer-signed: bool,
        seller-signed: bool,
        arbiter-signed: bool,
        created-at: uint,
        expiry-block: uint,
        description: (string-ascii 256)
    }
)

(define-map disputes
    uint
    {
        initiator: principal,
        reason: (string-ascii 512),
        created-at: uint,
        ai-resolution: (optional uint), ;; percentage to buyer (0-100)
        is-resolved: bool
    }
)

(define-map signatures
    { escrow-id: uint, signer: principal }
    { signed: bool, signed-at: uint }
)

(define-map escrow-balances
    uint
    uint
)

;; Read-only functions
(define-read-only (get-escrow (escrow-id uint))
    (map-get? escrows escrow-id)
)

(define-read-only (get-dispute (escrow-id uint))
    (map-get? disputes escrow-id)
)

(define-read-only (get-signature (escrow-id uint) (signer principal))
    (map-get? signatures { escrow-id: escrow-id, signer: signer })
)

(define-read-only (get-escrow-balance (escrow-id uint))
    (default-to u0 (map-get? escrow-balances escrow-id))
)

(define-read-only (get-current-block)
    burn-block-height
)

(define-read-only (is-escrow-expired (escrow-id uint))
    (match (map-get? escrows escrow-id)
        escrow-data (> burn-block-height (get expiry-block escrow-data))
        false
    )
)

;; Private functions
(define-private (calculate-fee (amount uint))
    (/ (* amount (var-get platform-fee-percentage)) u10000)
)

(define-private (check-signatures (escrow-id uint) (required uint))
    (let
        (
            (escrow-data (unwrap! (map-get? escrows escrow-id) false))
        )
        (let
            (
                (signature-count (+ 
                    (if (get buyer-signed escrow-data) u1 u0)
                    (if (get seller-signed escrow-data) u1 u0)
                    (if (get arbiter-signed escrow-data) u1 u0)
                ))
            )
            (>= signature-count required)
        )
    )
)

;; Public functions

;; Create new escrow
(define-public (create-escrow 
    (seller principal)
    (arbiter principal)
    (amount uint)
    (required-sigs uint)
    (expiry-blocks uint)
    (description (string-ascii 256))
)
    (let
        (
            (escrow-id (+ (var-get escrow-nonce) u1))
            (current-block burn-block-height)
        )
        (asserts! (> amount u0) err-invalid-amount)
        (asserts! (<= required-sigs u3) err-invalid-status)
        (asserts! (>= required-sigs u2) err-invalid-status)
        
        ;; Transfer funds to contract
        (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
        
        ;; Store escrow data
        (map-set escrows escrow-id {
            buyer: tx-sender,
            seller: seller,
            arbiter: arbiter,
            amount: amount,
            status: status-active,
            required-signatures: required-sigs,
            buyer-signed: false,
            seller-signed: false,
            arbiter-signed: false,
            created-at: current-block,
            expiry-block: (+ current-block expiry-blocks),
            description: description
        })
        
        (map-set escrow-balances escrow-id amount)
        (var-set escrow-nonce escrow-id)
        
        (ok escrow-id)
    )
)

;; Sign escrow completion
(define-public (sign-completion (escrow-id uint))
    (let
        (
            (escrow-data (unwrap! (map-get? escrows escrow-id) err-not-found))
            (current-block burn-block-height)
        )
        (asserts! (is-eq (get status escrow-data) status-active) err-invalid-status)
        (asserts! (<= current-block (get expiry-block escrow-data)) err-expired)
        
        (let
            (
                (is-buyer (is-eq tx-sender (get buyer escrow-data)))
                (is-seller (is-eq tx-sender (get seller escrow-data)))
                (is-arbiter (is-eq tx-sender (get arbiter escrow-data)))
            )
            (asserts! (or is-buyer (or is-seller is-arbiter)) err-unauthorized)
            
            ;; Check if already signed
            (asserts! (is-none (map-get? signatures { escrow-id: escrow-id, signer: tx-sender })) 
                err-already-signed)
            
            ;; Record signature
            (map-set signatures 
                { escrow-id: escrow-id, signer: tx-sender }
                { signed: true, signed-at: current-block }
            )
            
            ;; Update escrow signature flags
            (map-set escrows escrow-id
                (merge escrow-data {
                    buyer-signed: (if is-buyer true (get buyer-signed escrow-data)),
                    seller-signed: (if is-seller true (get seller-signed escrow-data)),
                    arbiter-signed: (if is-arbiter true (get arbiter-signed escrow-data))
                })
            )
            
            ;; Check if enough signatures to release funds
            (if (check-signatures escrow-id (get required-signatures escrow-data))
                (release-funds escrow-id)
                (ok true)
            )
        )
    )
)

;; Release funds to seller
(define-private (release-funds (escrow-id uint))
    (let
        (
            (escrow-data (unwrap! (map-get? escrows escrow-id) err-not-found))
            (amount (get amount escrow-data))
            (fee (calculate-fee amount))
            (seller-amount (- amount fee))
        )
        ;; Transfer to seller
        (try! (as-contract (stx-transfer? seller-amount tx-sender (get seller escrow-data))))
        
        ;; Transfer fee to contract owner
        (try! (as-contract (stx-transfer? fee tx-sender contract-owner)))
        
        ;; Update status
        (map-set escrows escrow-id
            (merge escrow-data { status: status-completed })
        )
        
        (map-set escrow-balances escrow-id u0)
        (ok true)
    )
)

;; Initiate dispute
(define-public (initiate-dispute (escrow-id uint) (reason (string-ascii 512)))
    (let
        (
            (escrow-data (unwrap! (map-get? escrows escrow-id) err-not-found))
            (current-block burn-block-height)
        )
        (asserts! (is-eq (get status escrow-data) status-active) err-invalid-status)
        (asserts! (is-none (map-get? disputes escrow-id)) err-dispute-exists)
        
        (let
            (
                (is-buyer (is-eq tx-sender (get buyer escrow-data)))
                (is-seller (is-eq tx-sender (get seller escrow-data)))
            )
            (asserts! (or is-buyer is-seller) err-unauthorized)
            
            ;; Create dispute
            (map-set disputes escrow-id {
                initiator: tx-sender,
                reason: reason,
                created-at: current-block,
                ai-resolution: none,
                is-resolved: false
            })
            
            ;; Update escrow status
            (map-set escrows escrow-id
                (merge escrow-data { status: status-disputed })
            )
            
            (ok true)
        )
    )
)

;; AI Oracle resolves dispute
(define-public (resolve-dispute (escrow-id uint) (buyer-percentage uint))
    (let
        (
            (escrow-data (unwrap! (map-get? escrows escrow-id) err-not-found))
            (dispute-data (unwrap! (map-get? disputes escrow-id) err-no-dispute))
        )
        (asserts! (is-eq tx-sender (var-get ai-oracle)) err-unauthorized)
        (asserts! (is-eq (get status escrow-data) status-disputed) err-invalid-status)
        (asserts! (<= buyer-percentage u100) err-invalid-amount)
        
        (let
            (
                (amount (get amount escrow-data))
                (fee (calculate-fee amount))
                (distributable (- amount fee))
                (buyer-share (/ (* distributable buyer-percentage) u100))
                (seller-share (- distributable buyer-share))
            )
            ;; Transfer to buyer
            (if (> buyer-share u0)
                (try! (as-contract (stx-transfer? buyer-share tx-sender (get buyer escrow-data))))
                true
            )
            
            ;; Transfer to seller
            (if (> seller-share u0)
                (try! (as-contract (stx-transfer? seller-share tx-sender (get seller escrow-data))))
                true
            )
            
            ;; Transfer fee
            (try! (as-contract (stx-transfer? fee tx-sender contract-owner)))
            
            ;; Update dispute
            (map-set disputes escrow-id
                (merge dispute-data {
                    ai-resolution: (some buyer-percentage),
                    is-resolved: true
                })
            )
            
            ;; Update escrow
            (map-set escrows escrow-id
                (merge escrow-data { status: status-resolved })
            )
            
            (map-set escrow-balances escrow-id u0)
            (ok true)
        )
    )
)

;; Cancel expired escrow (refund to buyer)
(define-public (cancel-expired-escrow (escrow-id uint))
    (let
        (
            (escrow-data (unwrap! (map-get? escrows escrow-id) err-not-found))
            (current-block burn-block-height)
        )
        (asserts! (> current-block (get expiry-block escrow-data)) err-not-expired)
        (asserts! (is-eq (get status escrow-data) status-active) err-invalid-status)
        
        (let
            (
                (amount (get amount escrow-data))
            )
            ;; Refund to buyer
            (try! (as-contract (stx-transfer? amount tx-sender (get buyer escrow-data))))
            
            ;; Update status
            (map-set escrows escrow-id
                (merge escrow-data { status: status-cancelled })
            )
            
            (map-set escrow-balances escrow-id u0)
            (ok true)
        )
    )
)

;; Admin functions
(define-public (set-ai-oracle (new-oracle principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set ai-oracle new-oracle)
        (ok true)
    )
)

(define-public (set-platform-fee (new-fee uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (<= new-fee u1000) err-invalid-amount) ;; Max 10%
        (var-set platform-fee-percentage new-fee)
        (ok true)
    )
)

;; Read-only admin functions
(define-read-only (get-ai-oracle)
    (var-get ai-oracle)
)

(define-read-only (get-platform-fee)
    (var-get platform-fee-percentage)
)

(define-read-only (get-escrow-nonce)
    (var-get escrow-nonce)
)