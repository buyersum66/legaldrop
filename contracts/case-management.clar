;; Legaldrop Case Management Contract
;; Handles case submission, voting, funding, and milestone tracking for Legal Aid DAO

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-UNAUTHORIZED (err u401))
(define-constant ERR-NOT-FOUND (err u404))
(define-constant ERR-INVALID-INPUT (err u400))
(define-constant ERR-ALREADY-EXISTS (err u409))
(define-constant ERR-INSUFFICIENT-FUNDS (err u402))
(define-constant ERR-VOTING-CLOSED (err u410))
(define-constant ERR-CASE-NOT-ACTIVE (err u411))
(define-constant ERR-INVALID-MILESTONE (err u412))
(define-constant ERR-FUNDING-TARGET-NOT-MET (err u413))

;; Case status constants
(define-constant STATUS-SUBMITTED u0)
(define-constant STATUS-UNDER-REVIEW u1)
(define-constant STATUS-VOTING-OPEN u2)
(define-constant STATUS-APPROVED u3)
(define-constant STATUS-FUNDED u4)
(define-constant STATUS-IN-PROGRESS u5)
(define-constant STATUS-COMPLETED u6)
(define-constant STATUS-REJECTED u7)
(define-constant STATUS-CANCELLED u8)

;; Milestone constants
(define-constant MILESTONE-INITIAL u1)
(define-constant MILESTONE-DISCOVERY u2)
(define-constant MILESTONE-FILING u3)
(define-constant MILESTONE-HEARINGS u4)
(define-constant MILESTONE-SETTLEMENT u5)
(define-constant MILESTONE-COMPLETION u6)

;; Data variables
(define-data-var next-case-id uint u1)
(define-data-var contract-admin principal CONTRACT-OWNER)
(define-data-var voting-period uint u2016) ;; ~14 days in blocks
(define-data-var min-funding-threshold uint u1000000) ;; 1 STX minimum
(define-data-var platform-fee-percentage uint u5) ;; 5% platform fee
(define-data-var total-cases-funded uint u0)
(define-data-var total-amount-raised uint u0)

;; Case data structure
(define-map cases
  { case-id: uint }
  {
    submitter: principal,
    title: (string-ascii 100),
    description: (string-ascii 1000),
    category: (string-ascii 50),
    funding-target: uint,
    funding-raised: uint,
    deadline: uint,
    status: uint,
    votes-for: uint,
    votes-against: uint,
    total-votes: uint,
    voting-deadline: uint,
    assigned-lawyer: (optional principal),
    created-at: uint,
    updated-at: uint,
    evidence-hash: (optional (buff 32)),
    urgency-level: uint
  }
)

;; Funding contributions tracking
(define-map case-contributions
  { case-id: uint, contributor: principal }
  {
    amount: uint,
    timestamp: uint,
    refunded: bool
  }
)

;; Case voting records
(define-map case-votes
  { case-id: uint, voter: principal }
  {
    vote: bool,
    voting-power: uint,
    timestamp: uint
  }
)

;; Milestone tracking
(define-map case-milestones
  { case-id: uint, milestone-id: uint }
  {
    description: (string-ascii 200),
    target-amount: uint,
    amount-released: uint,
    completed: bool,
    completion-timestamp: (optional uint),
    evidence-hash: (optional (buff 32))
  }
)

;; Lawyer registration and bidding
(define-map registered-lawyers
  { lawyer: principal }
  {
    name: (string-ascii 100),
    specialization: (string-ascii 100),
    experience-years: uint,
    success-rate: uint,
    cases-handled: uint,
    reputation-score: uint,
    is-active: bool,
    registered-at: uint
  }
)

;; Case bids from lawyers
(define-map case-bids
  { case-id: uint, lawyer: principal }
  {
    bid-amount: uint,
    proposed-timeline: uint,
    experience-relevance: (string-ascii 300),
    submitted-at: uint
  }
)

;; Contributor tracking for each case
(define-map case-contributor-list
  { case-id: uint }
  { contributors: (list 100 principal) }
)

;; Public Functions

;; Submit a new legal case
(define-public (submit-case
  (title (string-ascii 100))
  (description (string-ascii 1000))
  (category (string-ascii 50))
  (funding-target uint)
  (urgency-level uint)
  (evidence-hash (optional (buff 32)))
)
  (let
    (
      (case-id (var-get next-case-id))
      (current-time stacks-block-height)
      (deadline (+ current-time u144000)) ;; ~100 days
      (voting-deadline (+ current-time (var-get voting-period)))
    )
    ;; Validate inputs
    (asserts! (> (len title) u0) ERR-INVALID-INPUT)
    (asserts! (> (len description) u10) ERR-INVALID-INPUT)
    (asserts! (>= funding-target (var-get min-funding-threshold)) ERR-INVALID-INPUT)
    (asserts! (and (>= urgency-level u1) (<= urgency-level u5)) ERR-INVALID-INPUT)
    
    ;; Create case
    (map-set cases
      { case-id: case-id }
      {
        submitter: tx-sender,
        title: title,
        description: description,
        category: category,
        funding-target: funding-target,
        funding-raised: u0,
        deadline: deadline,
        status: STATUS-SUBMITTED,
        votes-for: u0,
        votes-against: u0,
        total-votes: u0,
        voting-deadline: voting-deadline,
        assigned-lawyer: none,
        created-at: current-time,
        updated-at: current-time,
        evidence-hash: evidence-hash,
        urgency-level: urgency-level
      }
    )
    
    ;; Initialize contributor list
    (map-set case-contributor-list { case-id: case-id } { contributors: (list) })
    
    ;; Initialize milestones
    (unwrap-panic (create-default-milestones case-id funding-target))
    
    ;; Increment case ID
    (var-set next-case-id (+ case-id u1))
    
    (ok case-id)
  )
)

;; Vote on a case (approve/reject)
(define-public (vote-on-case (case-id uint) (vote bool) (voting-power uint))
  (let
    (
      (case-data (unwrap! (map-get? cases { case-id: case-id }) ERR-NOT-FOUND))
      (current-time stacks-block-height)
    )
    ;; Check if voting is still open
    (asserts! (<= current-time (get voting-deadline case-data)) ERR-VOTING-CLOSED)
    (asserts! (is-eq (get status case-data) STATUS-VOTING-OPEN) ERR-CASE-NOT-ACTIVE)
    
    ;; Check if user already voted
    (asserts! (is-none (map-get? case-votes { case-id: case-id, voter: tx-sender })) ERR-ALREADY-EXISTS)
    
    ;; Record vote
    (map-set case-votes
      { case-id: case-id, voter: tx-sender }
      {
        vote: vote,
        voting-power: voting-power,
        timestamp: current-time
      }
    )
    
    ;; Update case vote counts
    (let
      (
        (new-votes-for (if vote (+ (get votes-for case-data) voting-power) (get votes-for case-data)))
        (new-votes-against (if vote (get votes-against case-data) (+ (get votes-against case-data) voting-power)))
        (new-total-votes (+ (get total-votes case-data) voting-power))
      )
      (map-set cases
        { case-id: case-id }
        (merge case-data {
          votes-for: new-votes-for,
          votes-against: new-votes-against,
          total-votes: new-total-votes,
          updated-at: current-time
        })
      )
    )
    
    (ok true)
  )
)

;; Contribute funds to an approved case
(define-public (contribute-to-case (case-id uint) (amount uint))
  (let
    (
      (case-data (unwrap! (map-get? cases { case-id: case-id }) ERR-NOT-FOUND))
      (current-time stacks-block-height)
    )
    ;; Validate case is approved and active for funding
    (asserts! (>= (get status case-data) STATUS-APPROVED) ERR-CASE-NOT-ACTIVE)
    (asserts! (< current-time (get deadline case-data)) ERR-VOTING-CLOSED)
    (asserts! (> amount u0) ERR-INVALID-INPUT)
    
    ;; Check if funding target already met
    (asserts! (< (get funding-raised case-data) (get funding-target case-data)) ERR-FUNDING-TARGET-NOT-MET)
    
    ;; Transfer STX to contract
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    
    ;; Record contribution
    (let
      (
        (existing-contribution (default-to { amount: u0, timestamp: u0, refunded: false }
          (map-get? case-contributions { case-id: case-id, contributor: tx-sender })))
        (new-amount (+ (get amount existing-contribution) amount))
      )
      (map-set case-contributions
        { case-id: case-id, contributor: tx-sender }
        {
          amount: new-amount,
          timestamp: current-time,
          refunded: false
        }
      )
    )
    
    ;; Update case funding
    (let
      (
        (new-funding-raised (+ (get funding-raised case-data) amount))
        (new-status (if (>= new-funding-raised (get funding-target case-data)) STATUS-FUNDED (get status case-data)))
      )
      (map-set cases
        { case-id: case-id }
        (merge case-data {
          funding-raised: new-funding-raised,
          status: new-status,
          updated-at: current-time
        })
      )
      
      ;; Update global stats
      (if (is-eq new-status STATUS-FUNDED)
        (begin
          (var-set total-cases-funded (+ (var-get total-cases-funded) u1))
          (var-set total-amount-raised (+ (var-get total-amount-raised) new-funding-raised))
        )
        true
      )
    )
    
    (ok amount)
  )
)

;; Register as a lawyer
(define-public (register-lawyer
  (name (string-ascii 100))
  (specialization (string-ascii 100))
  (experience-years uint)
)
  (let
    (
      (current-time stacks-block-height)
    )
    ;; Check if lawyer already registered
    (asserts! (is-none (map-get? registered-lawyers { lawyer: tx-sender })) ERR-ALREADY-EXISTS)
    
    (map-set registered-lawyers
      { lawyer: tx-sender }
      {
        name: name,
        specialization: specialization,
        experience-years: experience-years,
        success-rate: u0,
        cases-handled: u0,
        reputation-score: u100, ;; Start with base score
        is-active: true,
        registered-at: current-time
      }
    )
    
    (ok true)
  )
)

;; Bid on a case
(define-public (bid-on-case
  (case-id uint)
  (bid-amount uint)
  (proposed-timeline uint)
  (experience-relevance (string-ascii 300))
)
  (let
    (
      (case-data (unwrap! (map-get? cases { case-id: case-id }) ERR-NOT-FOUND))
      (lawyer-data (unwrap! (map-get? registered-lawyers { lawyer: tx-sender }) ERR-UNAUTHORIZED))
      (current-time stacks-block-height)
    )
    ;; Validate case is funded and lawyer is active
    (asserts! (is-eq (get status case-data) STATUS-FUNDED) ERR-CASE-NOT-ACTIVE)
    (asserts! (get is-active lawyer-data) ERR-UNAUTHORIZED)
    (asserts! (> bid-amount u0) ERR-INVALID-INPUT)
    
    ;; Check if already bid
    (asserts! (is-none (map-get? case-bids { case-id: case-id, lawyer: tx-sender })) ERR-ALREADY-EXISTS)
    
    (map-set case-bids
      { case-id: case-id, lawyer: tx-sender }
      {
        bid-amount: bid-amount,
        proposed-timeline: proposed-timeline,
        experience-relevance: experience-relevance,
        submitted-at: current-time
      }
    )
    
    (ok true)
  )
)

;; Complete a milestone
(define-public (complete-milestone
  (case-id uint)
  (milestone-id uint)
  (evidence-hash (optional (buff 32)))
)
  (let
    (
      (case-data (unwrap! (map-get? cases { case-id: case-id }) ERR-NOT-FOUND))
      (milestone-data (unwrap! (map-get? case-milestones { case-id: case-id, milestone-id: milestone-id }) ERR-NOT-FOUND))
      (current-time stacks-block-height)
    )
    ;; Only assigned lawyer can complete milestones
    (asserts! (is-eq (some tx-sender) (get assigned-lawyer case-data)) ERR-UNAUTHORIZED)
    (asserts! (not (get completed milestone-data)) ERR-ALREADY-EXISTS)
    (asserts! (is-eq (get status case-data) STATUS-IN-PROGRESS) ERR-CASE-NOT-ACTIVE)
    
    ;; Mark milestone as completed
    (map-set case-milestones
      { case-id: case-id, milestone-id: milestone-id }
      (merge milestone-data {
        completed: true,
        completion-timestamp: (some current-time),
        evidence-hash: evidence-hash
      })
    )
    
    ;; Release milestone payment
    (try! (as-contract (stx-transfer? (get target-amount milestone-data) tx-sender tx-sender)))
    
    (ok true)
  )
)

;; Read-Only Functions

;; Get case information
(define-read-only (get-case (case-id uint))
  (map-get? cases { case-id: case-id })
)

;; Get case contribution
(define-read-only (get-contribution (case-id uint) (contributor principal))
  (map-get? case-contributions { case-id: case-id, contributor: contributor })
)

;; Get case vote
(define-read-only (get-vote (case-id uint) (voter principal))
  (map-get? case-votes { case-id: case-id, voter: voter })
)

;; Get milestone info
(define-read-only (get-milestone (case-id uint) (milestone-id uint))
  (map-get? case-milestones { case-id: case-id, milestone-id: milestone-id })
)

;; Get lawyer info
(define-read-only (get-lawyer (lawyer principal))
  (map-get? registered-lawyers { lawyer: lawyer })
)

;; Get case bid
(define-read-only (get-case-bid (case-id uint) (lawyer principal))
  (map-get? case-bids { case-id: case-id, lawyer: lawyer })
)

;; Get total cases created
(define-read-only (get-total-cases)
  (- (var-get next-case-id) u1)
)

;; Get platform statistics
(define-read-only (get-platform-stats)
  {
    total-cases: (- (var-get next-case-id) u1),
    total-cases-funded: (var-get total-cases-funded),
    total-amount-raised: (var-get total-amount-raised),
    platform-fee-percentage: (var-get platform-fee-percentage)
  }
)

;; Private Functions

;; Create default milestones for a case
(define-private (create-default-milestones (case-id uint) (total-amount uint))
  (let
    (
      (milestone-amounts (list
        (/ (* total-amount u20) u100)  ;; 20% - Initial
        (/ (* total-amount u15) u100)  ;; 15% - Discovery
        (/ (* total-amount u25) u100)  ;; 25% - Filing
        (/ (* total-amount u20) u100)  ;; 20% - Hearings
        (/ (* total-amount u10) u100)  ;; 10% - Settlement
        (/ (* total-amount u10) u100)  ;; 10% - Completion
      ))
    )
    ;; Create each milestone
    (map-set case-milestones { case-id: case-id, milestone-id: MILESTONE-INITIAL }
      { description: "Case initiation and client consultation", target-amount: (unwrap-panic (element-at milestone-amounts u0)), amount-released: u0, completed: false, completion-timestamp: none, evidence-hash: none })
    (map-set case-milestones { case-id: case-id, milestone-id: MILESTONE-DISCOVERY }
      { description: "Evidence gathering and legal research", target-amount: (unwrap-panic (element-at milestone-amounts u1)), amount-released: u0, completed: false, completion-timestamp: none, evidence-hash: none })
    (map-set case-milestones { case-id: case-id, milestone-id: MILESTONE-FILING }
      { description: "Legal documents preparation and filing", target-amount: (unwrap-panic (element-at milestone-amounts u2)), amount-released: u0, completed: false, completion-timestamp: none, evidence-hash: none })
    (map-set case-milestones { case-id: case-id, milestone-id: MILESTONE-HEARINGS }
      { description: "Court appearances and hearings", target-amount: (unwrap-panic (element-at milestone-amounts u3)), amount-released: u0, completed: false, completion-timestamp: none, evidence-hash: none })
    (map-set case-milestones { case-id: case-id, milestone-id: MILESTONE-SETTLEMENT }
      { description: "Settlement negotiations", target-amount: (unwrap-panic (element-at milestone-amounts u4)), amount-released: u0, completed: false, completion-timestamp: none, evidence-hash: none })
    (map-set case-milestones { case-id: case-id, milestone-id: MILESTONE-COMPLETION }
      { description: "Case closure and final documentation", target-amount: (unwrap-panic (element-at milestone-amounts u5)), amount-released: u0, completed: false, completion-timestamp: none, evidence-hash: none })
    (ok true)
  )
)

;; Admin Functions

;; Update case status (admin only)
(define-public (update-case-status (case-id uint) (new-status uint))
  (let
    (
      (case-data (unwrap! (map-get? cases { case-id: case-id }) ERR-NOT-FOUND))
    )
    (asserts! (is-eq tx-sender (var-get contract-admin)) ERR-UNAUTHORIZED)
    
    (map-set cases
      { case-id: case-id }
      (merge case-data {
        status: new-status,
        updated-at: stacks-block-height
      })
    )
    
    (ok true)
  )
)

;; Assign lawyer to case (admin only)
(define-public (assign-lawyer (case-id uint) (lawyer principal))
  (let
    (
      (case-data (unwrap! (map-get? cases { case-id: case-id }) ERR-NOT-FOUND))
    )
    (asserts! (is-eq tx-sender (var-get contract-admin)) ERR-UNAUTHORIZED)
    (asserts! (is-some (map-get? registered-lawyers { lawyer: lawyer })) ERR-NOT-FOUND)
    
    (map-set cases
      { case-id: case-id }
      (merge case-data {
        assigned-lawyer: (some lawyer),
        status: STATUS-IN-PROGRESS,
        updated-at: stacks-block-height
      })
    )
    
    (ok true)
  )
)


;; title: case-management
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

