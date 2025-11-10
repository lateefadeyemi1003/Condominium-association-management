;; Condominium Association Manager
;; Property governance platform for collecting homeowner dues, assessing maintenance fees,
;; issuing violation notices, coordinating elections, and managing reserve funds

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-already-exists (err u103))
(define-constant err-invalid-amount (err u104))
(define-constant err-insufficient-funds (err u105))
(define-constant err-already-voted (err u106))
(define-constant err-election-closed (err u107))
(define-constant err-invalid-status (err u108))

;; Status constants
(define-constant status-active u1)
(define-constant status-inactive u2)
(define-constant status-delinquent u3)

(define-constant payment-paid u1)
(define-constant payment-pending u2)
(define-constant payment-late u3)

(define-constant violation-open u1)
(define-constant violation-resolved u2)
(define-constant violation-appealed u3)

;; Data Variables
(define-data-var homeowner-nonce uint u0)
(define-data-var payment-nonce uint u0)
(define-data-var assessment-nonce uint u0)
(define-data-var violation-nonce uint u0)
(define-data-var election-nonce uint u0)
(define-data-var reserve-balance uint u0)

;; Data Maps
(define-map homeowners
    { homeowner-id: uint }
    {
        unit-number: (string-ascii 16),
        owner-address: principal,
        status: uint,
        registration-date: uint,
        total-dues-paid: uint,
        outstanding-balance: uint
    }
)

(define-map unit-to-homeowner
    { unit-number: (string-ascii 16) }
    { homeowner-id: uint }
)

(define-map dues-payments
    { payment-id: uint }
    {
        homeowner-id: uint,
        amount: uint,
        payment-period: (string-ascii 32),
        payment-date: uint,
        status: uint,
        late-fee: uint
    }
)

(define-map assessments
    { assessment-id: uint }
    {
        description: (string-ascii 256),
        total-amount: uint,
        per-unit-amount: uint,
        effective-date: uint,
        deadline: uint,
        created-by: principal
    }
)

(define-map assessment-payments
    { homeowner-id: uint, assessment-id: uint }
    {
        amount-paid: uint,
        paid: bool,
        payment-date: (optional uint)
    }
)

(define-map violations
    { violation-id: uint }
    {
        homeowner-id: uint,
        violation-type: (string-ascii 64),
        description: (string-ascii 256),
        fine-amount: uint,
        status: uint,
        issue-date: uint,
        resolution-date: (optional uint),
        evidence-hash: (string-ascii 64)
    }
)

(define-map elections
    { election-id: uint }
    {
        position: (string-ascii 64),
        start-date: uint,
        end-date: uint,
        total-votes: uint,
        finalized: bool,
        winner: (optional principal)
    }
)

(define-map candidates
    { election-id: uint, candidate: principal }
    {
        vote-count: uint,
        registered-at: uint
    }
)

(define-map votes
    { election-id: uint, voter: principal }
    { voted: bool, candidate: principal }
)

(define-map board-members { member: principal } { authorized: bool })
(define-map homeowner-violations { homeowner-id: uint } { violation-count: uint })
(define-map homeowner-payments { homeowner-id: uint } { payment-count: uint })

;; Authorization Functions
(define-public (add-board-member (member principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (ok (map-set board-members { member: member } { authorized: true }))
    )
)

(define-public (remove-board-member (member principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (ok (map-set board-members { member: member } { authorized: false }))
    )
)

(define-read-only (is-board-member (member principal))
    (default-to false (get authorized (map-get? board-members { member: member })))
)

;; Homeowner Management
(define-public (register-homeowner
    (unit-number (string-ascii 16))
    (owner-address principal))
    (let
        (
            (homeowner-id (+ (var-get homeowner-nonce) u1))
        )
        (asserts! (or (is-eq tx-sender contract-owner) (is-board-member tx-sender)) err-unauthorized)
        (asserts! (is-none (map-get? unit-to-homeowner { unit-number: unit-number })) err-already-exists)
        
        (map-set homeowners
            { homeowner-id: homeowner-id }
            {
                unit-number: unit-number,
                owner-address: owner-address,
                status: status-active,
                registration-date: block-height,
                total-dues-paid: u0,
                outstanding-balance: u0
            }
        )
        (map-set unit-to-homeowner { unit-number: unit-number } { homeowner-id: homeowner-id })
        (var-set homeowner-nonce homeowner-id)
        (ok homeowner-id)
    )
)

(define-public (update-homeowner-status (homeowner-id uint) (new-status uint))
    (let
        (
            (homeowner (unwrap! (map-get? homeowners { homeowner-id: homeowner-id }) err-not-found))
        )
        (asserts! (or (is-eq tx-sender contract-owner) (is-board-member tx-sender)) err-unauthorized)
        (asserts! (<= new-status status-delinquent) err-invalid-status)
        
        (ok (map-set homeowners
            { homeowner-id: homeowner-id }
            (merge homeowner { status: new-status })
        ))
    )
)

(define-read-only (get-homeowner-info (homeowner-id uint))
    (ok (map-get? homeowners { homeowner-id: homeowner-id }))
)

(define-read-only (get-unit-owner (unit-number (string-ascii 16)))
    (match (map-get? unit-to-homeowner { unit-number: unit-number })
        mapping (ok (get homeowner-id mapping))
        err-not-found
    )
)

;; Dues Payment Operations
(define-public (record-dues-payment
    (homeowner-id uint)
    (amount uint)
    (payment-period (string-ascii 32)))
    (let
        (
            (payment-id (+ (var-get payment-nonce) u1))
            (homeowner (unwrap! (map-get? homeowners { homeowner-id: homeowner-id }) err-not-found))
            (payment-count (default-to u0 (get payment-count (map-get? homeowner-payments { homeowner-id: homeowner-id }))))
        )
        (asserts! (or (is-eq tx-sender contract-owner) (is-board-member tx-sender)) err-unauthorized)
        (asserts! (> amount u0) err-invalid-amount)
        
        (map-set dues-payments
            { payment-id: payment-id }
            {
                homeowner-id: homeowner-id,
                amount: amount,
                payment-period: payment-period,
                payment-date: block-height,
                status: payment-paid,
                late-fee: u0
            }
        )
        (map-set homeowners
            { homeowner-id: homeowner-id }
            (merge homeowner {
                total-dues-paid: (+ (get total-dues-paid homeowner) amount),
                outstanding-balance: (if (>= (get outstanding-balance homeowner) amount)
                    (- (get outstanding-balance homeowner) amount)
                    u0
                )
            })
        )
        (map-set homeowner-payments { homeowner-id: homeowner-id } { payment-count: (+ payment-count u1) })
        (var-set payment-nonce payment-id)
        (ok payment-id)
    )
)

(define-public (assess-late-fees (homeowner-id uint) (late-fee uint))
    (let
        (
            (homeowner (unwrap! (map-get? homeowners { homeowner-id: homeowner-id }) err-not-found))
        )
        (asserts! (or (is-eq tx-sender contract-owner) (is-board-member tx-sender)) err-unauthorized)
        
        (ok (map-set homeowners
            { homeowner-id: homeowner-id }
            (merge homeowner {
                outstanding-balance: (+ (get outstanding-balance homeowner) late-fee)
            })
        ))
    )
)

(define-read-only (get-payment-info (payment-id uint))
    (ok (map-get? dues-payments { payment-id: payment-id }))
)

(define-read-only (calculate-outstanding-balance (homeowner-id uint))
    (match (map-get? homeowners { homeowner-id: homeowner-id })
        homeowner (ok (get outstanding-balance homeowner))
        err-not-found
    )
)

;; Assessment Management
(define-public (create-assessment
    (description (string-ascii 256))
    (total-amount uint)
    (per-unit-amount uint)
    (deadline uint))
    (let
        (
            (assessment-id (+ (var-get assessment-nonce) u1))
        )
        (asserts! (or (is-eq tx-sender contract-owner) (is-board-member tx-sender)) err-unauthorized)
        (asserts! (> total-amount u0) err-invalid-amount)
        (asserts! (> deadline block-height) err-invalid-status)
        
        (map-set assessments
            { assessment-id: assessment-id }
            {
                description: description,
                total-amount: total-amount,
                per-unit-amount: per-unit-amount,
                effective-date: block-height,
                deadline: deadline,
                created-by: tx-sender
            }
        )
        (var-set assessment-nonce assessment-id)
        (ok assessment-id)
    )
)

(define-public (record-assessment-payment
    (homeowner-id uint)
    (assessment-id uint)
    (amount uint))
    (let
        (
            (homeowner (unwrap! (map-get? homeowners { homeowner-id: homeowner-id }) err-not-found))
            (assessment (unwrap! (map-get? assessments { assessment-id: assessment-id }) err-not-found))
        )
        (asserts! (or (is-eq tx-sender contract-owner) (is-board-member tx-sender)) err-unauthorized)
        (asserts! (> amount u0) err-invalid-amount)
        
        (ok (map-set assessment-payments
            { homeowner-id: homeowner-id, assessment-id: assessment-id }
            {
                amount-paid: amount,
                paid: true,
                payment-date: (some block-height)
            }
        ))
    )
)

(define-read-only (get-assessment-details (assessment-id uint))
    (ok (map-get? assessments { assessment-id: assessment-id }))
)

(define-read-only (get-assessment-payment-status (homeowner-id uint) (assessment-id uint))
    (ok (map-get? assessment-payments { homeowner-id: homeowner-id, assessment-id: assessment-id }))
)

;; Violation Management
(define-public (issue-violation
    (homeowner-id uint)
    (violation-type (string-ascii 64))
    (description (string-ascii 256))
    (fine-amount uint)
    (evidence-hash (string-ascii 64)))
    (let
        (
            (violation-id (+ (var-get violation-nonce) u1))
            (homeowner (unwrap! (map-get? homeowners { homeowner-id: homeowner-id }) err-not-found))
            (violation-count (default-to u0 (get violation-count (map-get? homeowner-violations { homeowner-id: homeowner-id }))))
        )
        (asserts! (or (is-eq tx-sender contract-owner) (is-board-member tx-sender)) err-unauthorized)
        
        (map-set violations
            { violation-id: violation-id }
            {
                homeowner-id: homeowner-id,
                violation-type: violation-type,
                description: description,
                fine-amount: fine-amount,
                status: violation-open,
                issue-date: block-height,
                resolution-date: none,
                evidence-hash: evidence-hash
            }
        )
        (map-set homeowners
            { homeowner-id: homeowner-id }
            (merge homeowner {
                outstanding-balance: (+ (get outstanding-balance homeowner) fine-amount)
            })
        )
        (map-set homeowner-violations { homeowner-id: homeowner-id } { violation-count: (+ violation-count u1) })
        (var-set violation-nonce violation-id)
        (ok violation-id)
    )
)

(define-public (update-violation-status
    (violation-id uint)
    (new-status uint))
    (let
        (
            (violation (unwrap! (map-get? violations { violation-id: violation-id }) err-not-found))
        )
        (asserts! (or (is-eq tx-sender contract-owner) (is-board-member tx-sender)) err-unauthorized)
        (asserts! (<= new-status violation-appealed) err-invalid-status)
        
        (ok (map-set violations
            { violation-id: violation-id }
            (merge violation {
                status: new-status,
                resolution-date: (some block-height)
            })
        ))
    )
)

(define-public (record-fine-payment (violation-id uint))
    (let
        (
            (violation (unwrap! (map-get? violations { violation-id: violation-id }) err-not-found))
        )
        (try! (update-violation-status violation-id violation-resolved))
        (ok true)
    )
)

(define-read-only (get-violation-info (violation-id uint))
    (ok (map-get? violations { violation-id: violation-id }))
)

(define-read-only (get-homeowner-violation-count (homeowner-id uint))
    (ok (default-to u0 (get violation-count (map-get? homeowner-violations { homeowner-id: homeowner-id }))))
)

;; Election Management
(define-public (create-election
    (position (string-ascii 64))
    (duration-blocks uint))
    (let
        (
            (election-id (+ (var-get election-nonce) u1))
            (end-date (+ block-height duration-blocks))
        )
        (asserts! (or (is-eq tx-sender contract-owner) (is-board-member tx-sender)) err-unauthorized)
        
        (map-set elections
            { election-id: election-id }
            {
                position: position,
                start-date: block-height,
                end-date: end-date,
                total-votes: u0,
                finalized: false,
                winner: none
            }
        )
        (var-set election-nonce election-id)
        (ok election-id)
    )
)

(define-public (register-candidate (election-id uint) (candidate principal))
    (let
        (
            (election (unwrap! (map-get? elections { election-id: election-id }) err-not-found))
        )
        (asserts! (or (is-eq tx-sender contract-owner) (is-board-member tx-sender)) err-unauthorized)
        (asserts! (not (get finalized election)) err-election-closed)
        
        (ok (map-set candidates
            { election-id: election-id, candidate: candidate }
            {
                vote-count: u0,
                registered-at: block-height
            }
        ))
    )
)

(define-public (cast-vote (election-id uint) (candidate principal))
    (let
        (
            (election (unwrap! (map-get? elections { election-id: election-id }) err-not-found))
            (candidate-info (unwrap! (map-get? candidates { election-id: election-id, candidate: candidate }) err-not-found))
            (existing-vote (map-get? votes { election-id: election-id, voter: tx-sender }))
        )
        (asserts! (is-none existing-vote) err-already-voted)
        (asserts! (not (get finalized election)) err-election-closed)
        (asserts! (<= block-height (get end-date election)) err-election-closed)
        
        (map-set votes
            { election-id: election-id, voter: tx-sender }
            { voted: true, candidate: candidate }
        )
        (map-set candidates
            { election-id: election-id, candidate: candidate }
            (merge candidate-info { vote-count: (+ (get vote-count candidate-info) u1) })
        )
        (map-set elections
            { election-id: election-id }
            (merge election { total-votes: (+ (get total-votes election) u1) })
        )
        (ok true)
    )
)

(define-public (finalize-election (election-id uint) (winner principal))
    (let
        (
            (election (unwrap! (map-get? elections { election-id: election-id }) err-not-found))
        )
        (asserts! (or (is-eq tx-sender contract-owner) (is-board-member tx-sender)) err-unauthorized)
        (asserts! (>= block-height (get end-date election)) err-election-closed)
        (asserts! (not (get finalized election)) err-already-exists)
        
        (ok (map-set elections
            { election-id: election-id }
            (merge election {
                finalized: true,
                winner: (some winner)
            })
        ))
    )
)

(define-read-only (get-election-info (election-id uint))
    (ok (map-get? elections { election-id: election-id }))
)

(define-read-only (get-candidate-votes (election-id uint) (candidate principal))
    (ok (map-get? candidates { election-id: election-id, candidate: candidate }))
)

;; Reserve Fund Management
(define-public (contribute-to-reserves (amount uint))
    (begin
        (asserts! (or (is-eq tx-sender contract-owner) (is-board-member tx-sender)) err-unauthorized)
        (asserts! (> amount u0) err-invalid-amount)
        (var-set reserve-balance (+ (var-get reserve-balance) amount))
        (ok true)
    )
)

(define-public (authorize-reserve-withdrawal (amount uint) (purpose (string-ascii 256)))
    (begin
        (asserts! (or (is-eq tx-sender contract-owner) (is-board-member tx-sender)) err-unauthorized)
        (asserts! (>= (var-get reserve-balance) amount) err-insufficient-funds)
        (var-set reserve-balance (- (var-get reserve-balance) amount))
        (ok true)
    )
)

(define-read-only (get-reserve-balance)
    (ok (var-get reserve-balance))
)

;; Analytics
(define-read-only (get-homeowner-count)
    (ok (var-get homeowner-nonce))
)

(define-read-only (get-total-payments)
    (ok (var-get payment-nonce))
)

(define-read-only (get-total-violations)
    (ok (var-get violation-nonce))
)

(define-read-only (get-total-assessments)
    (ok (var-get assessment-nonce))
)

(define-read-only (get-total-elections)
    (ok (var-get election-nonce))
)

