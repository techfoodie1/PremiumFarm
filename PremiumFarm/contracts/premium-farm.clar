;; ============================================================
;; PremiumFarm - Automated Options Selling Strategy on Stacks
;; Optimized for consistent premium collection
;; ============================================================

;; ---------------------------------------------
;; CONSTANTS
;; ---------------------------------------------

(define-constant CONTRACT-OWNER tx-sender)

(define-constant ERR-NOT-OWNER         (err u100))
(define-constant ERR-NOT-AUTHORIZED    (err u101))
(define-constant ERR-OPTION-NOT-FOUND  (err u102))
(define-constant ERR-OPTION-EXPIRED    (err u103))
(define-constant ERR-OPTION-ACTIVE     (err u104))
(define-constant ERR-INSUFFICIENT-COL  (err u105))
(define-constant ERR-ALREADY-EXERCISED (err u106))
(define-constant ERR-NOT-EXPIRED       (err u107))
(define-constant ERR-ZERO-AMOUNT       (err u108))
(define-constant ERR-BELOW-MIN-PREM    (err u109))
(define-constant ERR-VAULT-LOCKED      (err u110))

;; Basis points denominator (100% = 10000)
(define-constant BASIS-POINTS u10000)

;; Minimum premium rate: 0.5% of collateral (50 bps)
(define-constant MIN-PREMIUM-BPS u50)

;; Protocol fee: 5% of premium collected (500 bps of premium)
(define-constant PROTOCOL-FEE-BPS u500)

;; ---------------------------------------------
;; DATA VARS
;; ---------------------------------------------

(define-data-var next-option-id uint u1)
(define-data-var protocol-treasury uint u0)
(define-data-var vault-locked bool false)
(define-data-var total-premium-collected uint u0)
(define-data-var total-options-written uint u0)
(define-data-var total-options-expired-worthless uint u0)

;; ---------------------------------------------
;; DATA MAPS
;; ---------------------------------------------

;; Core option record
(define-map options
  { option-id: uint }
  {
    writer:          principal,   ;; seller / premium collector
    buyer:           principal,   ;; option buyer
    option-type:     (string-ascii 4),  ;; "CALL" or "PUT"
    collateral:      uint,        ;; STX locked as collateral (ustx)
    strike-price:    uint,        ;; strike in ustx per STX unit
    premium:         uint,        ;; premium paid by buyer (ustx)
    expiry-block:    uint,        ;; block height at expiry
    exercised:       bool,
    settled:         bool,
    creation-block:  uint
  }
)

;; Writer stats for performance tracking
(define-map writer-stats
  { writer: principal }
  {
    total-written:           uint,
    total-premium-earned:    uint,
    total-expired-worthless: uint,
    total-exercised-against: uint,
    active-collateral:       uint
  }
)

;; ---------------------------------------------
;; PRIVATE HELPERS
;; ---------------------------------------------

(define-private (get-writer-stats-or-default (writer principal))
  (default-to
    {
      total-written:           u0,
      total-premium-earned:    u0,
      total-expired-worthless: u0,
      total-exercised-against: u0,
      active-collateral:       u0
    }
    (map-get? writer-stats { writer: writer })
  )
)

(define-private (calculate-protocol-fee (premium uint))
  (/ (* premium PROTOCOL-FEE-BPS) BASIS-POINTS)
)

(define-private (calculate-min-premium (collateral uint))
  (/ (* collateral MIN-PREMIUM-BPS) BASIS-POINTS)
)

(define-private (update-writer-on-write (writer principal) (collateral uint) (premium uint))
  (let ((stats (get-writer-stats-or-default writer)))
    (map-set writer-stats
      { writer: writer }
      (merge stats {
        total-written:        (+ (get total-written stats) u1),
        total-premium-earned: (+ (get total-premium-earned stats) premium),
        active-collateral:    (+ (get active-collateral stats) collateral)
      })
    )
  )
)

(define-private (update-writer-on-expire (writer principal) (collateral uint))
  (let ((stats (get-writer-stats-or-default writer)))
    (map-set writer-stats
      { writer: writer }
      (merge stats {
        total-expired-worthless: (+ (get total-expired-worthless stats) u1),
        active-collateral:       (- (get active-collateral stats) collateral)
      })
    )
  )
)

(define-private (update-writer-on-exercise (writer principal) (collateral uint))
  (let ((stats (get-writer-stats-or-default writer)))
    (map-set writer-stats
      { writer: writer }
      (merge stats {
        total-exercised-against: (+ (get total-exercised-against stats) u1),
        active-collateral:       (- (get active-collateral stats) collateral)
      })
    )
  )
)

;; ---------------------------------------------
;; PUBLIC: WRITE OPTION (Sell Premium)
;; ---------------------------------------------

;; Writer locks collateral and receives premium upfront.
;; This is the core premium-farming action.
(define-public (write-option
    (option-type     (string-ascii 4))
    (collateral      uint)
    (strike-price    uint)
    (premium         uint)
    (expiry-block    uint)
    (buyer           principal))
  (let (
    (option-id   (var-get next-option-id))
    (min-premium (calculate-min-premium collateral))
    (fee         (calculate-protocol-fee premium))
    (net-premium (- premium fee))
  )
    ;; Guards
    (asserts! (not (var-get vault-locked))         ERR-VAULT-LOCKED)
    (asserts! (> collateral u0)                    ERR-ZERO-AMOUNT)
    (asserts! (> premium u0)                       ERR-ZERO-AMOUNT)
    (asserts! (>= premium min-premium)             ERR-BELOW-MIN-PREM)
    (asserts! (> expiry-block stacks-block-height)        ERR-OPTION-EXPIRED)
    (asserts! (or (is-eq option-type "CALL")
                  (is-eq option-type "PUT"))       ERR-NOT-AUTHORIZED)

    ;; Writer deposits collateral
    (try! (stx-transfer? collateral tx-sender (as-contract tx-sender)))

    ;; Buyer pays premium to writer (net of fee)
    (try! (stx-transfer? premium buyer tx-sender))

    ;; Protocol fee goes to treasury
    (var-set protocol-treasury (+ (var-get protocol-treasury) fee))

    ;; Store option
    (map-set options
      { option-id: option-id }
      {
        writer:         tx-sender,
        buyer:          buyer,
        option-type:    option-type,
        collateral:     collateral,
        strike-price:   strike-price,
        premium:        premium,
        expiry-block:   expiry-block,
        exercised:      false,
        settled:        false,
        creation-block: stacks-block-height
      }
    )

    ;; Update global stats
    (var-set next-option-id       (+ option-id u1))
    (var-set total-premium-collected (+ (var-get total-premium-collected) premium))
    (var-set total-options-written   (+ (var-get total-options-written) u1))

    ;; Update writer stats
    (update-writer-on-write tx-sender collateral net-premium)

    (ok option-id)
  )
)

;; ---------------------------------------------
;; PUBLIC: EXERCISE OPTION (Buyer action)
;; ---------------------------------------------

;; Buyer exercises before expiry. Writer's collateral is paid out.
(define-public (exercise-option (option-id uint))
  (let (
    (opt (unwrap! (map-get? options { option-id: option-id }) ERR-OPTION-NOT-FOUND))
  )
    ;; Guards
    (asserts! (is-eq tx-sender (get buyer opt))    ERR-NOT-AUTHORIZED)
    (asserts! (<= stacks-block-height (get expiry-block opt)) ERR-OPTION-EXPIRED)
    (asserts! (not (get exercised opt))            ERR-ALREADY-EXERCISED)
    (asserts! (not (get settled opt))              ERR-ALREADY-EXERCISED)

    ;; Pay collateral to buyer
    (try! (as-contract (stx-transfer? (get collateral opt) tx-sender (get buyer opt))))

    ;; Mark exercised
    (map-set options { option-id: option-id }
      (merge opt { exercised: true, settled: true })
    )

    ;; Update writer stats
    (update-writer-on-exercise (get writer opt) (get collateral opt))

    (ok true)
  )
)

;; ---------------------------------------------
;; PUBLIC: EXPIRE & RECLAIM (Writer action)
;; ---------------------------------------------

;; After expiry, writer reclaims collateral if option expired worthless.
;; This is the ideal outcome for premium farming.
(define-public (reclaim-expired-collateral (option-id uint))
  (let (
    (opt (unwrap! (map-get? options { option-id: option-id }) ERR-OPTION-NOT-FOUND))
  )
    ;; Guards
    (asserts! (is-eq tx-sender (get writer opt))   ERR-NOT-AUTHORIZED)
    (asserts! (> stacks-block-height (get expiry-block opt)) ERR-NOT-EXPIRED)
    (asserts! (not (get exercised opt))            ERR-ALREADY-EXERCISED)
    (asserts! (not (get settled opt))              ERR-ALREADY-EXERCISED)

    ;; Return collateral to writer
    (try! (as-contract (stx-transfer? (get collateral opt) tx-sender (get writer opt))))

    ;; Mark settled
    (map-set options { option-id: option-id }
      (merge opt { settled: true })
    )

    ;; Update global + writer stats
    (var-set total-options-expired-worthless
      (+ (var-get total-options-expired-worthless) u1))
    (update-writer-on-expire (get writer opt) (get collateral opt))

    (ok true)
  )
)

;; ---------------------------------------------
;; PUBLIC: ROLL OPTION (Writer convenience)
;; ---------------------------------------------

;; Reclaim an expired option and immediately write a new one in one tx.
(define-public (roll-option
    (expired-id      uint)
    (new-type        (string-ascii 4))
    (new-collateral  uint)
    (new-strike      uint)
    (new-premium     uint)
    (new-expiry      uint)
    (new-buyer       principal))
  (begin
    (try! (reclaim-expired-collateral expired-id))
    (try! (write-option new-type new-collateral new-strike new-premium new-expiry new-buyer))
    (ok true)
  )
)

;; ---------------------------------------------
;; ADMIN: WITHDRAW PROTOCOL FEES
;; ---------------------------------------------

(define-public (withdraw-treasury)
  (let ((amount (var-get protocol-treasury)))
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-OWNER)
    (asserts! (> amount u0)                    ERR-ZERO-AMOUNT)
    (var-set protocol-treasury u0)
    (as-contract (stx-transfer? amount tx-sender CONTRACT-OWNER))
  )
)

;; ---------------------------------------------
;; ADMIN: PAUSE / UNPAUSE
;; ---------------------------------------------

(define-public (set-vault-lock (locked bool))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-OWNER)
    (var-set vault-locked locked)
    (ok locked)
  )
)

;; ---------------------------------------------
;; READ-ONLY: QUERIES
;; ---------------------------------------------

(define-read-only (get-option (option-id uint))
  (map-get? options { option-id: option-id })
)

(define-read-only (get-writer-stats (writer principal))
  (get-writer-stats-or-default writer)
)

(define-read-only (get-protocol-stats)
  {
    total-options-written:          (var-get total-options-written),
    total-premium-collected:        (var-get total-premium-collected),
    total-options-expired-worthless: (var-get total-options-expired-worthless),
    protocol-treasury:              (var-get protocol-treasury),
    vault-locked:                   (var-get vault-locked),
    next-option-id:                 (var-get next-option-id)
  }
)

(define-read-only (is-option-expired (option-id uint))
  (match (map-get? options { option-id: option-id })
    opt (> stacks-block-height (get expiry-block opt))
    false
  )
)

(define-read-only (is-option-exercisable (option-id uint))
  (match (map-get? options { option-id: option-id })
    opt (and
          (not (get exercised opt))
          (not (get settled opt))
          (<= stacks-block-height (get expiry-block opt)))
    false
  )
)

(define-read-only (get-min-premium (collateral uint))
  (calculate-min-premium collateral)
)

(define-read-only (get-protocol-fee (premium uint))
  (calculate-protocol-fee premium)
)