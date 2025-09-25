;; Peer-to-Peer Lending Pool Contract
;; Facilitate loans with automated interest calculations and collateral management

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-unauthorized (err u101))
(define-constant err-loan-not-found (err u102))
(define-constant err-insufficient-funds (err u103))
(define-constant err-invalid-amount (err u104))
(define-constant err-loan-already-funded (err u105))
(define-constant err-payment-overdue (err u106))
(define-constant err-insufficient-collateral (err u107))
(define-constant err-loan-defaulted (err u108))
(define-constant err-invalid-terms (err u109))
(define-constant err-not-borrower (err u110))
(define-constant err-not-lender (err u111))

;; Data Variables
(define-data-var loan-counter uint u0)
(define-data-var total-loans-funded uint u0)
(define-data-var total-loans-repaid uint u0)
(define-data-var platform-fee-rate uint u250) ;; 2.5% in basis points

;; Data Maps
(define-map loan-requests
  { loan-id: uint }
  {
    borrower: principal,
    amount: uint,
    interest-rate: uint, ;; Basis points (e.g., 500 = 5%)
    term-months: uint,
    purpose: (string-ascii 100),
    collateral-required: uint,
    collateral-deposited: uint,
    created-at: uint,
    status: (string-ascii 20), ;; "pending", "funded", "active", "repaid", "defaulted"
    credit-score: uint,
    risk-level: (string-ascii 10) ;; "low", "medium", "high"
  }
)

(define-map funded-loans
  { loan-id: uint }
  {
    lender: principal,
    amount-funded: uint,
    funding-date: uint,
    monthly-payment: uint,
    total-payments-due: uint,
    payments-made: uint,
    last-payment-date: uint,
    next-payment-due: uint,
    total-interest-paid: uint,
    is-active: bool
  }
)

(define-map borrower-profiles
  { borrower: principal }
  {
    total-borrowed: uint,
    active-loans: uint,
    completed-loans: uint,
    defaulted-loans: uint,
    credit-score: uint,
    last-activity: uint,
    total-interest-paid: uint
  }
)

(define-map lender-profiles
  { lender: principal }
  {
    total-lent: uint,
    active-loans: uint,
    completed-loans: uint,
    total-interest-earned: uint,
    avg-return-rate: uint,
    last-activity: uint,
    risk-tolerance: (string-ascii 10)
  }
)

(define-map loan-collateral
  { loan-id: uint }
  {
    collateral-type: (string-ascii 50),
    collateral-amount: uint,
    collateral-value: uint,
    liquidation-threshold: uint,
    is-locked: bool,
    deposited-at: uint
  }
)

(define-map payment-schedules
  { loan-id: uint, payment-number: uint }
  {
    due-date: uint,
    amount-due: uint,
    principal-portion: uint,
    interest-portion: uint,
    is-paid: bool,
    paid-date: (optional uint),
    late-fee: uint
  }
)

;; Private Functions
(define-private (is-contract-owner)
  (is-eq tx-sender contract-owner)
)

(define-private (calculate-monthly-payment (principal uint) (annual-rate uint) (months uint))
  (let
    (
      (monthly-rate (/ annual-rate (* u12 u10000)))
      (numerator (* principal monthly-rate))
      (denominator (- u1 (pow (+ u1 monthly-rate) (- u0 months))))
    )
    (if (is-eq monthly-rate u0)
      (/ principal months)
      (/ numerator denominator)
    )
  )
)

(define-private (calculate-credit-score (borrower principal))
  ;; Simplified credit scoring based on payment history
  (match (map-get? borrower-profiles { borrower: borrower })
    profile
    (let
      (
        (completed (get completed-loans profile))
        (defaulted (get defaulted-loans profile))
        (total-loans (+ completed defaulted))
        (success-rate (if (> total-loans u0) (/ (* completed u100) total-loans) u100))
      )
      (if (>= success-rate u95)
        u850
        (if (>= success-rate u85)
          u750
          (if (>= success-rate u70)
            u650
            (if (>= success-rate u50)
              u550
              u450
            )
          )
        )
      )
    )
    u600 ;; Default score for new borrowers
  )
)

(define-private (update-borrower-profile (borrower principal) (loan-amount uint))
  (let
    (
      (current-profile (default-to
        { total-borrowed: u0, active-loans: u0, completed-loans: u0, defaulted-loans: u0, 
          credit-score: u600, last-activity: u0, total-interest-paid: u0 }
        (map-get? borrower-profiles { borrower: borrower })
      ))
    )
    (map-set borrower-profiles
      { borrower: borrower }
      (merge current-profile {
        total-borrowed: (+ (get total-borrowed current-profile) loan-amount),
        active-loans: (+ (get active-loans current-profile) u1),
        credit-score: (calculate-credit-score borrower),
        last-activity: stacks-block-height
      })
    )
  )
)

(define-private (update-lender-profile (lender principal) (loan-amount uint))
  (let
    (
      (current-profile (default-to
        { total-lent: u0, active-loans: u0, completed-loans: u0, total-interest-earned: u0,
          avg-return-rate: u0, last-activity: u0, risk-tolerance: "medium" }
        (map-get? lender-profiles { lender: lender })
      ))
    )
    (map-set lender-profiles
      { lender: lender }
      (merge current-profile {
        total-lent: (+ (get total-lent current-profile) loan-amount),
        active-loans: (+ (get active-loans current-profile) u1),
        last-activity: stacks-block-height
      })
    )
  )
)

;; Public Functions

;; Create a loan request
(define-public (create-loan-request
  (amount uint)
  (interest-rate uint)
  (term-months uint)
  (purpose (string-ascii 100))
  (collateral-required uint)
)
  (let
    (
      (loan-id (+ (var-get loan-counter) u1))
      (borrower-score (calculate-credit-score tx-sender))
      (risk-level (if (>= borrower-score u750)
        "low"
        (if (>= borrower-score u650)
          "medium"
          "high"
        )
      ))
    )
    (asserts! (> amount u0) err-invalid-amount)
    (asserts! (<= interest-rate u5000) err-invalid-terms) ;; Max 50% APR
    (asserts! (and (>= term-months u1) (<= term-months u60)) err-invalid-terms) ;; 1-60 months
    
    (var-set loan-counter loan-id)
    (map-set loan-requests
      { loan-id: loan-id }
      {
        borrower: tx-sender,
        amount: amount,
        interest-rate: interest-rate,
        term-months: term-months,
        purpose: purpose,
        collateral-required: collateral-required,
        collateral-deposited: u0,
        created-at: stacks-block-height,
        status: "pending",
        credit-score: borrower-score,
        risk-level: risk-level
      }
    )
    (ok loan-id)
  )
)

;; Fund a loan request
(define-public (fund-loan (loan-id uint))
  (let
    (
      (loan (unwrap! (map-get? loan-requests { loan-id: loan-id }) err-loan-not-found))
      (monthly-payment (calculate-monthly-payment 
        (get amount loan) 
        (get interest-rate loan) 
        (get term-months loan)
      ))
    )
    (asserts! (is-eq (get status loan) "pending") err-loan-already-funded)
    (asserts! (not (is-eq tx-sender (get borrower loan))) err-unauthorized)
    (asserts! (>= (get collateral-deposited loan) (get collateral-required loan)) err-insufficient-collateral)
    
    ;; Update loan status
    (map-set loan-requests
      { loan-id: loan-id }
      (merge loan { status: "funded" })
    )
    
    ;; Create funded loan record
    (map-set funded-loans
      { loan-id: loan-id }
      {
        lender: tx-sender,
        amount-funded: (get amount loan),
        funding-date: stacks-block-height,
        monthly-payment: monthly-payment,
        total-payments-due: (get term-months loan),
        payments-made: u0,
        last-payment-date: u0,
        next-payment-due: (+ stacks-block-height u4320), ;; ~30 days
        total-interest-paid: u0,
        is-active: true
      }
    )
    
    ;; Update profiles
    (update-borrower-profile (get borrower loan) (get amount loan))
    (update-lender-profile tx-sender (get amount loan))
    (var-set total-loans-funded (+ (var-get total-loans-funded) u1))
    
    (ok true)
  )
)

;; Deposit collateral for a loan
(define-public (deposit-collateral
  (loan-id uint)
  (collateral-type (string-ascii 50))
  (collateral-amount uint)
  (collateral-value uint)
)
  (let
    (
      (loan (unwrap! (map-get? loan-requests { loan-id: loan-id }) err-loan-not-found))
    )
    (asserts! (is-eq tx-sender (get borrower loan)) err-not-borrower)
    (asserts! (is-eq (get status loan) "pending") err-loan-already-funded)
    (asserts! (> collateral-value u0) err-invalid-amount)
    
    ;; Store collateral information
    (map-set loan-collateral
      { loan-id: loan-id }
      {
        collateral-type: collateral-type,
        collateral-amount: collateral-amount,
        collateral-value: collateral-value,
        liquidation-threshold: (/ (* collateral-value u80) u100), ;; 80% LTV
        is-locked: true,
        deposited-at: stacks-block-height
      }
    )
    
    ;; Update loan with collateral deposited
    (map-set loan-requests
      { loan-id: loan-id }
      (merge loan { collateral-deposited: collateral-value })
    )
    
    (ok true)
  )
)

;; Make loan payment
(define-public (make-payment (loan-id uint) (payment-amount uint))
  (let
    (
      (loan (unwrap! (map-get? loan-requests { loan-id: loan-id }) err-loan-not-found))
      (funded-loan (unwrap! (map-get? funded-loans { loan-id: loan-id }) err-loan-not-found))
    )
    (asserts! (is-eq tx-sender (get borrower loan)) err-not-borrower)
    (asserts! (get is-active funded-loan) err-loan-not-found)
    (asserts! (>= payment-amount (get monthly-payment funded-loan)) err-invalid-amount)
    
    (let
      (
        (payments-made (+ (get payments-made funded-loan) u1))
        (interest-portion (/ (* (get amount-funded funded-loan) (get interest-rate loan)) (* u12 u10000)))
        (principal-portion (- payment-amount interest-portion))
        (platform-fee (/ (* payment-amount (var-get platform-fee-rate)) u10000))
        (net-payment (- payment-amount platform-fee))
      )
      
      ;; Update funded loan
      (map-set funded-loans
        { loan-id: loan-id }
        (merge funded-loan {
          payments-made: payments-made,
          last-payment-date: stacks-block-height,
          next-payment-due: (+ stacks-block-height u4320),
          total-interest-paid: (+ (get total-interest-paid funded-loan) interest-portion),
          is-active: (< payments-made (get total-payments-due funded-loan))
        })
      )
      
      ;; If loan is completed
      (if (>= payments-made (get total-payments-due funded-loan))
        (begin
          (map-set loan-requests
            { loan-id: loan-id }
            (merge loan { status: "repaid" })
          )
          (var-set total-loans-repaid (+ (var-get total-loans-repaid) u1))
        )
        true
      )
      
      (ok payment-amount)
    )
  )
)

;; Liquidate collateral for defaulted loan
(define-public (liquidate-collateral (loan-id uint))
  (let
    (
      (loan (unwrap! (map-get? loan-requests { loan-id: loan-id }) err-loan-not-found))
      (funded-loan (unwrap! (map-get? funded-loans { loan-id: loan-id }) err-loan-not-found))
      (collateral (unwrap! (map-get? loan-collateral { loan-id: loan-id }) err-insufficient-collateral))
    )
    (asserts! (or (is-eq tx-sender (get lender funded-loan)) (is-contract-owner)) err-unauthorized)
    (asserts! (> stacks-block-height (+ (get next-payment-due funded-loan) u4320)) err-payment-overdue) ;; 30 days late
    (asserts! (get is-locked collateral) err-insufficient-collateral)
    
    ;; Mark loan as defaulted
    (map-set loan-requests
      { loan-id: loan-id }
      (merge loan { status: "defaulted" })
    )
    
    ;; Unlock collateral for lender
    (map-set loan-collateral
      { loan-id: loan-id }
      (merge collateral { is-locked: false })
    )
    
    (ok true)
  )
)

;; Read-only Functions

;; Get loan request information
(define-read-only (get-loan-request (loan-id uint))
  (map-get? loan-requests { loan-id: loan-id })
)

;; Get funded loan information
(define-read-only (get-funded-loan (loan-id uint))
  (map-get? funded-loans { loan-id: loan-id })
)

;; Get borrower profile
(define-read-only (get-borrower-profile (borrower principal))
  (map-get? borrower-profiles { borrower: borrower })
)

;; Get lender profile
(define-read-only (get-lender-profile (lender principal))
  (map-get? lender-profiles { lender: lender })
)

;; Get loan collateral information
(define-read-only (get-loan-collateral (loan-id uint))
  (map-get? loan-collateral { loan-id: loan-id })
)

;; Calculate loan metrics
(define-read-only (calculate-loan-metrics (loan-id uint))
  (match (map-get? loan-requests { loan-id: loan-id })
    loan
    (let
      (
        (monthly-payment (calculate-monthly-payment 
          (get amount loan) 
          (get interest-rate loan) 
          (get term-months loan)
        ))
        (total-payments (* monthly-payment (get term-months loan)))
        (total-interest (- total-payments (get amount loan)))
      )
      (ok {
        loan-amount: (get amount loan),
        monthly-payment: monthly-payment,
        total-interest: total-interest,
        total-payments: total-payments,
        apr: (get interest-rate loan)
      })
    )
    err-loan-not-found
  )
)

;; Get platform statistics
(define-read-only (get-platform-stats)
  {
    total-loans: (var-get loan-counter),
    loans-funded: (var-get total-loans-funded),
    loans-repaid: (var-get total-loans-repaid),
    platform-fee-rate: (var-get platform-fee-rate)
  }
)

;; Check if loan is eligible for liquidation
(define-read-only (is-liquidation-eligible (loan-id uint))
  (match (map-get? funded-loans { loan-id: loan-id })
    funded-loan
    (and
      (get is-active funded-loan)
      (> stacks-block-height (+ (get next-payment-due funded-loan) u4320))
    )
    false
  )
)

;; title: lending-pool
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

