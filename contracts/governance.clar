
;; Legaldrop Governance Contract
;; Manages DAO governance, member registration, and voting power calculations

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-UNAUTHORIZED (err u401))
(define-constant ERR-NOT-FOUND (err u404))
(define-constant ERR-INVALID-INPUT (err u400))
(define-constant ERR-ALREADY-EXISTS (err u409))
(define-constant ERR-INSUFFICIENT-FUNDS (err u402))
(define-constant ERR-PROPOSAL-EXPIRED (err u410))
(define-constant ERR-VOTING-CLOSED (err u411))
(define-constant ERR-PROPOSAL-NOT-ACTIVE (err u412))
(define-constant ERR-INSUFFICIENT-VOTING-POWER (err u413))
(define-constant ERR-QUORUM-NOT-MET (err u414))

;; Proposal types
(define-constant PROPOSAL-TYPE-PARAMETER u1)
(define-constant PROPOSAL-TYPE-FUNDING u2)
(define-constant PROPOSAL-TYPE-GOVERNANCE u3)
(define-constant PROPOSAL-TYPE-EMERGENCY u4)

;; Proposal status
(define-constant PROPOSAL-STATUS-ACTIVE u0)
(define-constant PROPOSAL-STATUS-PASSED u1)
(define-constant PROPOSAL-STATUS-REJECTED u2)
(define-constant PROPOSAL-STATUS-EXPIRED u3)
(define-constant PROPOSAL-STATUS-EXECUTED u4)

;; Member tiers
(define-constant TIER-BRONZE u1)
(define-constant TIER-SILVER u2)
(define-constant TIER-GOLD u3)
(define-constant TIER-PLATINUM u4)

;; Data variables
(define-data-var next-proposal-id uint u1)
(define-data-var next-member-id uint u1)
(define-data-var contract-admin principal CONTRACT-OWNER)
(define-data-var total-members uint u0)
(define-data-var total-voting-power uint u0)
(define-data-var min-proposal-threshold uint u1000) ;; Minimum voting power to create proposal
(define-data-var proposal-duration uint u2016) ;; ~14 days in blocks
(define-data-var quorum-percentage uint u20) ;; 20% quorum required
(define-data-var treasury-balance uint u0)
(define-data-var governance-token-supply uint u0)

;; Member registration and voting power
(define-map dao-members
  { member: principal }
  {
    member-id: uint,
    voting-power: uint,
    contribution-total: uint,
    tier: uint,
    reputation-score: uint,
    proposals-created: uint,
    votes-cast: uint,
    joined-at: uint,
    last-activity: uint,
    is-active: bool,
    delegated-to: (optional principal),
    governance-tokens: uint
  }
)

;; Proposal management
(define-map proposals
  { proposal-id: uint }
  {
    proposer: principal,
    title: (string-ascii 100),
    description: (string-ascii 1000),
    proposal-type: uint,
    target-contract: (optional principal),
    target-function: (optional (string-ascii 50)),
    parameters: (optional (buff 256)),
    funding-amount: uint,
    votes-for: uint,
    votes-against: uint,
    total-votes: uint,
    status: uint,
    created-at: uint,
    voting-deadline: uint,
    execution-deadline: uint,
    executed-at: (optional uint),
    min-voting-power-required: uint
  }
)

;; Proposal voting records
(define-map proposal-votes
  { proposal-id: uint, voter: principal }
  {
    vote: bool,
    voting-power: uint,
    timestamp: uint,
    delegated-power: uint
  }
)

;; Vote delegation
(define-map vote-delegations
  { delegator: principal, delegatee: principal }
  {
    voting-power-delegated: uint,
    created-at: uint,
    is-active: bool
  }
)

;; Governance parameters that can be updated via proposals
(define-map governance-parameters
  { parameter-name: (string-ascii 50) }
  {
    value: uint,
    last-updated: uint,
    updated-by: principal
  }
)

;; Member contribution history
(define-map member-contributions
  { member: principal, contribution-id: uint }
  {
    amount: uint,
    contribution-type: uint, ;; 1=STX, 2=work, 3=referral
    timestamp: uint,
    case-id: (optional uint)
  }
)

;; Reward distribution tracking
(define-map member-rewards
  { member: principal }
  {
    total-earned: uint,
    total-claimed: uint,
    last-claim: uint,
    voting-rewards: uint,
    proposal-rewards: uint,
    participation-rewards: uint
  }
)

;; Governance token staking
(define-map token-stakes
  { staker: principal }
  {
    staked-amount: uint,
    stake-timestamp: uint,
    lock-period: uint,
    rewards-earned: uint
  }
)

;; Public Functions

;; Register as a DAO member
(define-public (register-member)
  (let
    (
      (member-id (var-get next-member-id))
      (current-time stacks-block-height)
    )
    ;; Check if already a member
    (asserts! (is-none (map-get? dao-members { member: tx-sender })) ERR-ALREADY-EXISTS)
    
    ;; Register member
    (map-set dao-members
      { member: tx-sender }
      {
        member-id: member-id,
        voting-power: u100, ;; Base voting power
        contribution-total: u0,
        tier: TIER-BRONZE,
        reputation-score: u100, ;; Base reputation
        proposals-created: u0,
        votes-cast: u0,
        joined-at: current-time,
        last-activity: current-time,
        is-active: true,
        delegated-to: none,
        governance-tokens: u0
      }
    )
    
    ;; Initialize member rewards
    (map-set member-rewards
      { member: tx-sender }
      {
        total-earned: u0,
        total-claimed: u0,
        last-claim: u0,
        voting-rewards: u0,
        proposal-rewards: u0,
        participation-rewards: u0
      }
    )
    
    ;; Update counters
    (var-set next-member-id (+ member-id u1))
    (var-set total-members (+ (var-get total-members) u1))
    (var-set total-voting-power (+ (var-get total-voting-power) u100))
    
    (ok member-id)
  )
)

;; Create a new governance proposal
(define-public (create-proposal
  (title (string-ascii 100))
  (description (string-ascii 1000))
  (proposal-type uint)
  (funding-amount uint)
  (target-contract (optional principal))
  (target-function (optional (string-ascii 50)))
  (parameters (optional (buff 256)))
)
  (let
    (
      (proposal-id (var-get next-proposal-id))
      (member-data (unwrap! (map-get? dao-members { member: tx-sender }) ERR-UNAUTHORIZED))
      (current-time stacks-block-height)
      (voting-deadline (+ current-time (var-get proposal-duration)))
      (execution-deadline (+ voting-deadline u1440)) ;; +10 days for execution
    )
    ;; Check member has sufficient voting power
    (asserts! (>= (get voting-power member-data) (var-get min-proposal-threshold)) ERR-INSUFFICIENT-VOTING-POWER)
    (asserts! (> (len title) u0) ERR-INVALID-INPUT)
    (asserts! (> (len description) u10) ERR-INVALID-INPUT)
    (asserts! (and (>= proposal-type u1) (<= proposal-type u4)) ERR-INVALID-INPUT)
    
    ;; Create proposal
    (map-set proposals
      { proposal-id: proposal-id }
      {
        proposer: tx-sender,
        title: title,
        description: description,
        proposal-type: proposal-type,
        target-contract: target-contract,
        target-function: target-function,
        parameters: parameters,
        funding-amount: funding-amount,
        votes-for: u0,
        votes-against: u0,
        total-votes: u0,
        status: PROPOSAL-STATUS-ACTIVE,
        created-at: current-time,
        voting-deadline: voting-deadline,
        execution-deadline: execution-deadline,
        executed-at: none,
        min-voting-power-required: (calculate-quorum)
      }
    )
    
    ;; Update member stats
    (map-set dao-members
      { member: tx-sender }
      (merge member-data {
        proposals-created: (+ (get proposals-created member-data) u1),
        last-activity: current-time
      })
    )
    
    ;; Increment proposal ID
    (var-set next-proposal-id (+ proposal-id u1))
    
    (ok proposal-id)
  )
)

;; Vote on a proposal
(define-public (vote-on-proposal (proposal-id uint) (vote bool))
  (let
    (
      (proposal-data (unwrap! (map-get? proposals { proposal-id: proposal-id }) ERR-NOT-FOUND))
      (member-data (unwrap! (map-get? dao-members { member: tx-sender }) ERR-UNAUTHORIZED))
      (current-time stacks-block-height)
      (effective-voting-power (calculate-effective-voting-power tx-sender))
    )
    ;; Check voting is still open
    (asserts! (< current-time (get voting-deadline proposal-data)) ERR-VOTING-CLOSED)
    (asserts! (is-eq (get status proposal-data) PROPOSAL-STATUS-ACTIVE) ERR-PROPOSAL-NOT-ACTIVE)
    
    ;; Check if already voted
    (asserts! (is-none (map-get? proposal-votes { proposal-id: proposal-id, voter: tx-sender })) ERR-ALREADY-EXISTS)
    
    ;; Record vote
    (map-set proposal-votes
      { proposal-id: proposal-id, voter: tx-sender }
      {
        vote: vote,
        voting-power: effective-voting-power,
        timestamp: current-time,
        delegated-power: u0 ;; TODO: Calculate delegated power
      }
    )
    
    ;; Update proposal vote counts
    (let
      (
        (new-votes-for (if vote (+ (get votes-for proposal-data) effective-voting-power) (get votes-for proposal-data)))
        (new-votes-against (if vote (get votes-against proposal-data) (+ (get votes-against proposal-data) effective-voting-power)))
        (new-total-votes (+ (get total-votes proposal-data) effective-voting-power))
      )
      (map-set proposals
        { proposal-id: proposal-id }
        (merge proposal-data {
          votes-for: new-votes-for,
          votes-against: new-votes-against,
          total-votes: new-total-votes
        })
      )
      
      ;; Check if proposal should be resolved
      (if (>= new-total-votes (get min-voting-power-required proposal-data))
        (try! (resolve-proposal proposal-id))
        true
      )
    )
    
    ;; Update member stats
    (map-set dao-members
      { member: tx-sender }
      (merge member-data {
        votes-cast: (+ (get votes-cast member-data) u1),
        last-activity: current-time
      })
    )
    
    ;; Reward voting participation
    (unwrap-panic (reward-voting-participation tx-sender effective-voting-power))
    
    (ok true)
  )
)

;; Delegate voting power to another member
(define-public (delegate-voting-power (delegatee principal) (power-amount uint))
  (let
    (
      (delegator-data (unwrap! (map-get? dao-members { member: tx-sender }) ERR-UNAUTHORIZED))
      (delegatee-data (unwrap! (map-get? dao-members { member: delegatee }) ERR-NOT-FOUND))
      (current-time stacks-block-height)
    )
    ;; Validate delegation
    (asserts! (not (is-eq tx-sender delegatee)) ERR-INVALID-INPUT)
    (asserts! (<= power-amount (get voting-power delegator-data)) ERR-INSUFFICIENT-VOTING-POWER)
    (asserts! (> power-amount u0) ERR-INVALID-INPUT)
    
    ;; Create delegation
    (map-set vote-delegations
      { delegator: tx-sender, delegatee: delegatee }
      {
        voting-power-delegated: power-amount,
        created-at: current-time,
        is-active: true
      }
    )
    
    ;; Update delegator
    (map-set dao-members
      { member: tx-sender }
      (merge delegator-data {
        delegated-to: (some delegatee),
        voting-power: (- (get voting-power delegator-data) power-amount)
      })
    )
    
    ;; Update delegatee
    (map-set dao-members
      { member: delegatee }
      (merge delegatee-data {
        voting-power: (+ (get voting-power delegatee-data) power-amount)
      })
    )
    
    (ok true)
  )
)

;; Contribute STX to increase voting power
(define-public (contribute-stx (amount uint))
  (let
    (
      (member-data (unwrap! (map-get? dao-members { member: tx-sender }) ERR-UNAUTHORIZED))
      (current-time stacks-block-height)
      (voting-power-increase (/ amount u10000)) ;; 1 voting power per 0.01 STX
    )
    (asserts! (> amount u0) ERR-INVALID-INPUT)
    
    ;; Transfer STX to treasury
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    
    ;; Update member data
    (let
      (
        (new-contribution-total (+ (get contribution-total member-data) amount))
        (new-voting-power (+ (get voting-power member-data) voting-power-increase))
        (new-tier (calculate-member-tier new-contribution-total))
      )
      (map-set dao-members
        { member: tx-sender }
        (merge member-data {
          voting-power: new-voting-power,
          contribution-total: new-contribution-total,
          tier: new-tier,
          last-activity: current-time
        })
      )
    )
    
    ;; Update global stats
    (var-set treasury-balance (+ (var-get treasury-balance) amount))
    (var-set total-voting-power (+ (var-get total-voting-power) voting-power-increase))
    
    (ok voting-power-increase)
  )
)

;; Claim governance rewards
(define-public (claim-rewards)
  (let
    (
      (member-data (unwrap! (map-get? dao-members { member: tx-sender }) ERR-UNAUTHORIZED))
      (reward-data (unwrap! (map-get? member-rewards { member: tx-sender }) ERR-NOT-FOUND))
      (claimable-amount (- (get total-earned reward-data) (get total-claimed reward-data)))
      (current-time stacks-block-height)
    )
    (asserts! (> claimable-amount u0) ERR-INSUFFICIENT-FUNDS)
    
    ;; Transfer rewards
    (try! (as-contract (stx-transfer? claimable-amount tx-sender tx-sender)))
    
    ;; Update reward data
    (map-set member-rewards
      { member: tx-sender }
      (merge reward-data {
        total-claimed: (+ (get total-claimed reward-data) claimable-amount),
        last-claim: current-time
      })
    )
    
    (ok claimable-amount)
  )
)

;; Read-Only Functions

;; Get member information
(define-read-only (get-member (member principal))
  (map-get? dao-members { member: member })
)

;; Get proposal information
(define-read-only (get-proposal (proposal-id uint))
  (map-get? proposals { proposal-id: proposal-id })
)

;; Get proposal vote
(define-read-only (get-proposal-vote (proposal-id uint) (voter principal))
  (map-get? proposal-votes { proposal-id: proposal-id, voter: voter })
)

;; Get member rewards
(define-read-only (get-member-rewards (member principal))
  (map-get? member-rewards { member: member })
)

;; Get governance statistics
(define-read-only (get-governance-stats)
  {
    total-members: (var-get total-members),
    total-voting-power: (var-get total-voting-power),
    total-proposals: (- (var-get next-proposal-id) u1),
    treasury-balance: (var-get treasury-balance),
    quorum-percentage: (var-get quorum-percentage)
  }
)

;; Check if member can create proposals
(define-read-only (can-create-proposal (member principal))
  (match (map-get? dao-members { member: member })
    member-data (>= (get voting-power member-data) (var-get min-proposal-threshold))
    false
  )
)

;; Private Functions

;; Calculate effective voting power (including delegations)
(define-private (calculate-effective-voting-power (member principal))
  (match (map-get? dao-members { member: member })
    member-data (get voting-power member-data)
    u0
  )
)

;; Calculate member tier based on contributions
(define-private (calculate-member-tier (contribution-total uint))
  (if (>= contribution-total u10000000) ;; 10 STX
    TIER-PLATINUM
    (if (>= contribution-total u5000000) ;; 5 STX
      TIER-GOLD
      (if (>= contribution-total u1000000) ;; 1 STX
        TIER-SILVER
        TIER-BRONZE
      )
    )
  )
)

;; Calculate quorum requirement
(define-private (calculate-quorum)
  (/ (* (var-get total-voting-power) (var-get quorum-percentage)) u100)
)

;; Resolve proposal based on voting results
(define-private (resolve-proposal (proposal-id uint))
  (let
    (
      (proposal-data (unwrap! (map-get? proposals { proposal-id: proposal-id }) ERR-NOT-FOUND))
      (votes-for (get votes-for proposal-data))
      (votes-against (get votes-against proposal-data))
      (new-status (if (> votes-for votes-against) PROPOSAL-STATUS-PASSED PROPOSAL-STATUS-REJECTED))
    )
    (map-set proposals
      { proposal-id: proposal-id }
      (merge proposal-data {
        status: new-status
      })
    )
    
    ;; Reward proposer if proposal passed
    (if (is-eq new-status PROPOSAL-STATUS-PASSED)
      (unwrap-panic (reward-proposal-success (get proposer proposal-data)))
      true
    )
    
    (ok true)
  )
)

;; Reward voting participation
(define-private (reward-voting-participation (member principal) (voting-power uint))
  (let
    (
      (reward-data (default-to {
        total-earned: u0, total-claimed: u0, last-claim: u0,
        voting-rewards: u0, proposal-rewards: u0, participation-rewards: u0
      } (map-get? member-rewards { member: member })))
      (reward-amount (/ voting-power u100)) ;; 1% of voting power as reward
    )
    (map-set member-rewards
      { member: member }
      (merge reward-data {
        total-earned: (+ (get total-earned reward-data) reward-amount),
        voting-rewards: (+ (get voting-rewards reward-data) reward-amount)
      })
    )
    (ok true)
  )
)

;; Reward successful proposal creation
(define-private (reward-proposal-success (proposer principal))
  (let
    (
      (reward-data (default-to {
        total-earned: u0, total-claimed: u0, last-claim: u0,
        voting-rewards: u0, proposal-rewards: u0, participation-rewards: u0
      } (map-get? member-rewards { member: proposer })))
      (reward-amount u100000) ;; 0.1 STX reward for successful proposal
    )
    (map-set member-rewards
      { member: proposer }
      (merge reward-data {
        total-earned: (+ (get total-earned reward-data) reward-amount),
        proposal-rewards: (+ (get proposal-rewards reward-data) reward-amount)
      })
    )
    (ok true)
  )
)

;; Admin Functions

;; Update governance parameters (admin only)
(define-public (update-parameter (parameter-name (string-ascii 50)) (new-value uint))
  (begin
    (asserts! (is-eq tx-sender (var-get contract-admin)) ERR-UNAUTHORIZED)
    
    (map-set governance-parameters
      { parameter-name: parameter-name }
      {
        value: new-value,
        last-updated: stacks-block-height,
        updated-by: tx-sender
      }
    )
    
    (ok true)
  )
)

