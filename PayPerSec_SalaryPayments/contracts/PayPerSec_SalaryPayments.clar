;; Pay-per-Second Salary Payment Contract for Gig Workers
;; Uses timestamp-based tracking instead of block height

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-insufficient-balance (err u103))
(define-constant err-invalid-amount (err u104))
(define-constant err-not-active (err u105))
(define-constant err-unauthorized (err u106))

;; Data Variables
(define-data-var contract-paused bool false)

;; Data Maps
(define-map gig-workers
    principal
    {
        employer: principal,
        rate-per-second: uint,  ;; in micro-STX (1 STX = 1,000,000 micro-STX)
        start-timestamp: uint,
        last-withdrawal-timestamp: uint,
        total-earned: uint,
        total-withdrawn: uint,
        is-active: bool
    }
)

(define-map employer-balances
    principal
    uint
)

;; Read-only functions
(define-read-only (get-worker-info (worker principal))
    (map-get? gig-workers worker)
)

(define-read-only (get-employer-balance (employer principal))
    (default-to u0 (map-get? employer-balances employer))
)

(define-read-only (calculate-earned-amount (worker principal) (current-timestamp uint))
    (match (map-get? gig-workers worker)
        worker-data
        (let
            (
                (time-worked (if (> current-timestamp (get last-withdrawal-timestamp worker-data))
                                (- current-timestamp (get last-withdrawal-timestamp worker-data))
                                u0))
                (earned (* time-worked (get rate-per-second worker-data)))
            )
            (ok earned)
        )
        (err err-not-found)
    )
)

(define-read-only (get-available-earnings (worker principal) (current-timestamp uint))
    (calculate-earned-amount worker current-timestamp)
)

(define-read-only (is-contract-paused)
    (var-get contract-paused)
)

;; Public functions

;; Employer deposits funds
(define-public (deposit-funds (amount uint))
    (let
        (
            (current-balance (get-employer-balance tx-sender))
        )
        (asserts! (> amount u0) err-invalid-amount)
        (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
        (map-set employer-balances tx-sender (+ current-balance amount))
        (ok true)
    )
)

;; Employer registers a gig worker
(define-public (register-worker (worker principal) (rate-per-second uint) (start-timestamp uint))
    (begin
        (asserts! (> rate-per-second u0) err-invalid-amount)
        (asserts! (is-none (map-get? gig-workers worker)) err-already-exists)
        (asserts! (not (var-get contract-paused)) err-not-active)
        
        (map-set gig-workers worker {
            employer: tx-sender,
            rate-per-second: rate-per-second,
            start-timestamp: start-timestamp,
            last-withdrawal-timestamp: start-timestamp,
            total-earned: u0,
            total-withdrawn: u0,
            is-active: true
        })
        (ok true)
    )
)

;; Worker withdraws earned salary
(define-public (withdraw-salary (current-timestamp uint))
    (let
        (
            (worker-data (unwrap! (map-get? gig-workers tx-sender) err-not-found))
            (employer (get employer worker-data))
            (employer-balance (get-employer-balance employer))
            (time-worked (if (> current-timestamp (get last-withdrawal-timestamp worker-data))
                            (- current-timestamp (get last-withdrawal-timestamp worker-data))
                            u0))
            (earned-amount (* time-worked (get rate-per-second worker-data)))
        )
        (asserts! (get is-active worker-data) err-not-active)
        (asserts! (> earned-amount u0) err-invalid-amount)
        (asserts! (>= employer-balance earned-amount) err-insufficient-balance)
        (asserts! (not (var-get contract-paused)) err-not-active)
        
        ;; Transfer funds from contract to worker
        (try! (as-contract (stx-transfer? earned-amount tx-sender tx-sender)))
        
        ;; Update employer balance
        (map-set employer-balances employer (- employer-balance earned-amount))
        
        ;; Update worker data
        (map-set gig-workers tx-sender (merge worker-data {
            last-withdrawal-timestamp: current-timestamp,
            total-earned: (+ (get total-earned worker-data) earned-amount),
            total-withdrawn: (+ (get total-withdrawn worker-data) earned-amount)
        }))
        
        (ok earned-amount)
    )
)

;; Employer updates worker's rate
(define-public (update-worker-rate (worker principal) (new-rate uint) (current-timestamp uint))
    (let
        (
            (worker-data (unwrap! (map-get? gig-workers worker) err-not-found))
        )
        (asserts! (is-eq tx-sender (get employer worker-data)) err-unauthorized)
        (asserts! (> new-rate u0) err-invalid-amount)
        
        ;; Calculate and record earnings up to this point
        (let
            (
                (time-worked (if (> current-timestamp (get last-withdrawal-timestamp worker-data))
                                (- current-timestamp (get last-withdrawal-timestamp worker-data))
                                u0))
                (earned-amount (* time-worked (get rate-per-second worker-data)))
            )
            (map-set gig-workers worker (merge worker-data {
                rate-per-second: new-rate,
                last-withdrawal-timestamp: current-timestamp,
                total-earned: (+ (get total-earned worker-data) earned-amount)
            }))
        )
        (ok true)
    )
)

;; Employer deactivates a worker
(define-public (deactivate-worker (worker principal))
    (let
        (
            (worker-data (unwrap! (map-get? gig-workers worker) err-not-found))
        )
        (asserts! (is-eq tx-sender (get employer worker-data)) err-unauthorized)
        
        (map-set gig-workers worker (merge worker-data {
            is-active: false
        }))
        (ok true)
    )
)

;; Employer reactivates a worker
(define-public (reactivate-worker (worker principal) (restart-timestamp uint))
    (let
        (
            (worker-data (unwrap! (map-get? gig-workers worker) err-not-found))
        )
        (asserts! (is-eq tx-sender (get employer worker-data)) err-unauthorized)
        
        (map-set gig-workers worker (merge worker-data {
            is-active: true,
            last-withdrawal-timestamp: restart-timestamp
        }))
        (ok true)
    )
)

;; Employer withdraws unused funds
(define-public (withdraw-employer-funds (amount uint))
    (let
        (
            (current-balance (get-employer-balance tx-sender))
        )
        (asserts! (> amount u0) err-invalid-amount)
        (asserts! (>= current-balance amount) err-insufficient-balance)
        
        (try! (as-contract (stx-transfer? amount tx-sender tx-sender)))
        (map-set employer-balances tx-sender (- current-balance amount))
        (ok true)
    )
)

;; Admin function to pause contract
(define-public (pause-contract)
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set contract-paused true)
        (ok true)
    )
)

;; Admin function to unpause contract
(define-public (unpause-contract)
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set contract-paused false)
        (ok true)
    )
)