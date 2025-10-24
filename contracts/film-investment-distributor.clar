;; Film Investment Distributor Smart Contract
;; Manages investor pools, tracks revenue, calculates returns based on investment tier, and distributes payments automatically

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-invalid-amount (err u103))
(define-constant err-insufficient-funds (err u104))
(define-constant err-project-inactive (err u105))
(define-constant err-unauthorized (err u106))
(define-constant err-invalid-tier (err u107))
(define-constant err-distribution-locked (err u108))

;; Investment tier multipliers (in basis points, 10000 = 1.0x)
(define-constant tier-seed-multiplier u15000)     ;; 1.5x
(define-constant tier-early-multiplier u13000)    ;; 1.3x
(define-constant tier-standard-multiplier u10000) ;; 1.0x

;; Platform fee in basis points (200 = 2%)
(define-constant platform-fee-bps u200)

;; Data Variables
(define-data-var total-projects-count uint u0)
(define-data-var platform-treasury uint u0)

;; Investment Tiers
(define-data-var seed-tier-name (string-ascii 20) "seed")
(define-data-var early-tier-name (string-ascii 20) "early")
(define-data-var standard-tier-name (string-ascii 20) "standard")

;; Data Maps

;; Project information
(define-map projects
    { project-id: uint }
    {
        creator: principal,
        name: (string-utf8 100),
        total-investment: uint,
        total-revenue: uint,
        total-distributed: uint,
        active: bool,
        production-cost: uint,
        cost-recovered: bool,
        created-at: uint
    }
)

;; Investor information per project
(define-map investors
    { project-id: uint, investor: principal }
    {
        amount: uint,
        tier: (string-ascii 20),
        total-received: uint,
        last-claim-block: uint
    }
)

;; Revenue records
(define-map revenue-entries
    { project-id: uint, entry-id: uint }
    {
        amount: uint,
        source: (string-ascii 50),
        recorded-at: uint,
        recorded-by: principal
    }
)

;; Distribution history
(define-map distribution-history
    { project-id: uint, distribution-id: uint }
    {
        amount: uint,
        distributed-at: uint,
        recipients-count: uint
    }
)

;; Project revenue entry counter
(define-map project-revenue-count
    { project-id: uint }
    { count: uint }
)

;; Project distribution counter
(define-map project-distribution-count
    { project-id: uint }
    { count: uint }
)

;; Project investor count
(define-map project-investor-count
    { project-id: uint }
    { count: uint }
)

;; Read-only functions

(define-read-only (get-project (project-id uint))
    (map-get? projects { project-id: project-id })
)

(define-read-only (get-investor (project-id uint) (investor principal))
    (map-get? investors { project-id: project-id, investor: investor })
)

(define-read-only (get-revenue-entry (project-id uint) (entry-id uint))
    (map-get? revenue-entries { project-id: project-id, entry-id: entry-id })
)

(define-read-only (get-distribution (project-id uint) (distribution-id uint))
    (map-get? distribution-history { project-id: project-id, distribution-id: distribution-id })
)

(define-read-only (get-total-projects)
    (var-get total-projects-count)
)

(define-read-only (get-platform-treasury)
    (var-get platform-treasury)
)

(define-read-only (get-tier-multiplier (tier (string-ascii 20)))
    (if (is-eq tier "seed")
        (ok tier-seed-multiplier)
        (if (is-eq tier "early")
            (ok tier-early-multiplier)
            (if (is-eq tier "standard")
                (ok tier-standard-multiplier)
                err-invalid-tier
            )
        )
    )
)

(define-read-only (calculate-investor-share (project-id uint) (investor principal))
    (let (
        (project-data (unwrap! (get-project project-id) err-not-found))
        (investor-data (unwrap! (get-investor project-id investor) err-not-found))
        (tier-multiplier (unwrap! (get-tier-multiplier (get tier investor-data)) err-invalid-tier))
        (investment-amount (get amount investor-data))
        (total-investment (get total-investment project-data))
        (available-revenue (get total-revenue project-data))
    )
        (if (> total-investment u0)
            (ok (/ (* (* investment-amount tier-multiplier) available-revenue) (* total-investment u10000)))
            (ok u0)
        )
    )
)

;; Public functions

(define-public (create-project (name (string-utf8 100)) (production-cost uint))
    (let (
        (project-id (+ (var-get total-projects-count) u1))
    )
        (asserts! (> production-cost u0) err-invalid-amount)
        (map-set projects
            { project-id: project-id }
            {
                creator: tx-sender,
                name: name,
                total-investment: u0,
                total-revenue: u0,
                total-distributed: u0,
                active: true,
                production-cost: production-cost,
                cost-recovered: false,
                created-at: stacks-block-height
            }
        )
        (map-set project-investor-count { project-id: project-id } { count: u0 })
        (map-set project-revenue-count { project-id: project-id } { count: u0 })
        (map-set project-distribution-count { project-id: project-id } { count: u0 })
        (var-set total-projects-count project-id)
        (ok project-id)
    )
)

(define-public (invest (project-id uint) (amount uint) (tier (string-ascii 20)))
    (let (
        (project (unwrap! (get-project project-id) err-not-found))
        (existing-investor (get-investor project-id tx-sender))
    )
        (asserts! (get active project) err-project-inactive)
        (asserts! (> amount u0) err-invalid-amount)
        (asserts! (is-none existing-investor) err-already-exists)
        (asserts! (or (is-eq tier "seed") (or (is-eq tier "early") (is-eq tier "standard"))) err-invalid-tier)
        
        (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
        
        (map-set investors
            { project-id: project-id, investor: tx-sender }
            {
                amount: amount,
                tier: tier,
                total-received: u0,
                last-claim-block: stacks-block-height
            }
        )
        
        (map-set projects
            { project-id: project-id }
            (merge project { total-investment: (+ (get total-investment project) amount) })
        )
        
        (let (
            (investor-count-data (unwrap! (map-get? project-investor-count { project-id: project-id }) err-not-found))
        )
            (map-set project-investor-count
                { project-id: project-id }
                { count: (+ (get count investor-count-data) u1) }
            )
        )
        
        (ok true)
    )
)

(define-public (record-revenue (project-id uint) (amount uint) (source (string-ascii 50)))
    (let (
        (project (unwrap! (get-project project-id) err-not-found))
        (revenue-count-data (unwrap! (map-get? project-revenue-count { project-id: project-id }) err-not-found))
        (entry-id (+ (get count revenue-count-data) u1))
        (platform-fee (/ (* amount platform-fee-bps) u10000))
        (net-revenue (- amount platform-fee))
    )
        (asserts! (is-eq tx-sender (get creator project)) err-unauthorized)
        (asserts! (get active project) err-project-inactive)
        (asserts! (> amount u0) err-invalid-amount)
        
        (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
        
        (map-set revenue-entries
            { project-id: project-id, entry-id: entry-id }
            {
                amount: amount,
                source: source,
                recorded-at: stacks-block-height,
                recorded-by: tx-sender
            }
        )
        
        (map-set project-revenue-count
            { project-id: project-id }
            { count: entry-id }
        )
        
        (var-set platform-treasury (+ (var-get platform-treasury) platform-fee))
        
        (map-set projects
            { project-id: project-id }
            (merge project { total-revenue: (+ (get total-revenue project) net-revenue) })
        )
        
        (ok entry-id)
    )
)

(define-public (distribute-returns (project-id uint) (investor principal))
    (let (
        (project (unwrap! (get-project project-id) err-not-found))
        (investor-data (unwrap! (get-investor project-id investor) err-not-found))
        (share (unwrap! (calculate-investor-share project-id investor) err-not-found))
        (already-received (get total-received investor-data))
        (pending-amount (if (> share already-received) (- share already-received) u0))
    )
        (asserts! (get active project) err-project-inactive)
        (asserts! (> pending-amount u0) err-insufficient-funds)
        
        (try! (as-contract (stx-transfer? pending-amount tx-sender investor)))
        
        (map-set investors
            { project-id: project-id, investor: investor }
            (merge investor-data {
                total-received: (+ already-received pending-amount),
                last-claim-block: stacks-block-height
            })
        )
        
        (map-set projects
            { project-id: project-id }
            (merge project { total-distributed: (+ (get total-distributed project) pending-amount) })
        )
        
        (ok pending-amount)
    )
)

(define-public (toggle-project-status (project-id uint))
    (let (
        (project (unwrap! (get-project project-id) err-not-found))
    )
        (asserts! (is-eq tx-sender (get creator project)) err-unauthorized)
        (map-set projects
            { project-id: project-id }
            (merge project { active: (not (get active project)) })
        )
        (ok (not (get active project)))
    )
)

(define-public (withdraw-platform-fees (recipient principal) (amount uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (<= amount (var-get platform-treasury)) err-insufficient-funds)
        (try! (as-contract (stx-transfer? amount tx-sender recipient)))
        (var-set platform-treasury (- (var-get platform-treasury) amount))
        (ok true)
    )
)

;; title: film-investment-distributor
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

