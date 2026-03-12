;; MechForce - Synthetic Asset Contract for Industrial Automation Index Tracking
;; Tracks a synthetic index representing industrial automation sector performance.
;; Users can mint, redeem, and trade synthetic MECH tokens backed by collateral.

;; ============================================================
;; CONSTANTS
;; ============================================================

(define-constant CONTRACT-OWNER tx-sender)

(define-constant ERR-NOT-OWNER             (err u100))
(define-constant ERR-NOT-AUTHORIZED        (err u101))
(define-constant ERR-INVALID-AMOUNT        (err u102))
(define-constant ERR-INSUFFICIENT-BALANCE  (err u103))
(define-constant ERR-INSUFFICIENT-COLLAT   (err u104))
(define-constant ERR-POSITION-NOT-FOUND    (err u105))
(define-constant ERR-BELOW-MIN-COLLAT      (err u106))
(define-constant ERR-ORACLE-STALE          (err u107))
(define-constant ERR-PAUSED                (err u108))
(define-constant ERR-ZERO-PRICE            (err u109))
(define-constant ERR-EXCEEDS-SUPPLY-CAP    (err u110))
(define-constant ERR-ALREADY-INITIALIZED   (err u111))
(define-constant ERR-SELF-LIQUIDATION      (err u112))
(define-constant ERR-NOT-LIQUIDATABLE      (err u113))
(define-constant ERR-TRANSFER-FAILED       (err u114))
(define-constant ERR-ALLOWANCE-EXCEEDED    (err u115))

;; Collateralization ratios (basis points, 10000 = 100%)
(define-constant MIN-COLLAT-RATIO   u15000)  ;; 150% minimum collateralization
(define-constant LIQ-COLLAT-RATIO   u12000)  ;; 120% liquidation threshold
(define-constant LIQ-PENALTY        u1000)   ;; 10% liquidation penalty
(define-constant LIQ-REWARD         u500)    ;; 5% reward to liquidator

;; Fee rates (basis points)
(define-constant MINT-FEE-BPS    u30)   ;; 0.30% mint fee
(define-constant REDEEM-FEE-BPS  u30)   ;; 0.30% redeem fee
(define-constant TRADE-FEE-BPS   u20)   ;; 0.20% trade fee

(define-constant PRECISION u1000000)     ;; 6 decimal places
(define-constant BPS-DENOM  u10000)      ;; basis point denominator
(define-constant MAX-ORACLE-AGE u144)    ;; ~24 hours in Stacks blocks

;; ============================================================
;; DATA VARS
;; ============================================================

(define-data-var contract-paused     bool  false)
(define-data-var total-supply        uint  u0)
(define-data-var supply-cap          uint  u1000000000000)  ;; 1 million MECH (6 decimals)
(define-data-var total-collateral    uint  u0)              ;; in micro-STX
(define-data-var accumulated-fees    uint  u0)              ;; in micro-STX
(define-data-var oracle-price        uint  u0)              ;; price in micro-STX per MECH unit
(define-data-var oracle-last-updated uint  u0)              ;; block height of last update
(define-data-var oracle-provider     principal CONTRACT-OWNER)
(define-data-var index-name          (string-ascii 64) "MechForce Industrial Automation Index")
(define-data-var index-symbol        (string-ascii 10) "MECH")
(define-data-var index-decimals      uint u6)

;; ============================================================
;; DATA MAPS
;; ============================================================

;; MECH token balances
(define-map balances principal uint)

;; Spend allowances: owner -> spender -> amount
(define-map allowances
  { owner: principal, spender: principal }
  uint)

;; Collateral positions per user
(define-map positions
  principal
  {
    collateral:    uint,   ;; micro-STX deposited
    mech-minted:   uint,   ;; MECH tokens minted against this collateral
    opened-at:     uint,   ;; block height when position was opened
    last-updated:  uint    ;; block height of last position update
  })

;; Authorized oracle providers
(define-map authorized-oracles principal bool)

;; Per-user accrued rewards from providing collateral
(define-map user-rewards principal uint)

;; ============================================================
;; PRIVATE HELPERS
;; ============================================================

(define-private (is-owner)
  (is-eq tx-sender CONTRACT-OWNER))

(define-private (is-authorized-oracle (caller principal))
  (default-to false (map-get? authorized-oracles caller)))

(define-private (not-paused)
  (not (var-get contract-paused)))

(define-private (get-balance-of (account principal))
  (default-to u0 (map-get? balances account)))

(define-private (get-allowance-of (owner principal) (spender principal))
  (default-to u0 (map-get? allowances { owner: owner, spender: spender })))

;; Calculate collateralization ratio in basis points (BPS)
;; Returns (collateral-value / mech-value) * BPS-DENOM
(define-private (calc-collat-ratio (collateral uint) (mech-minted uint) (price uint))
  (if (or (is-eq mech-minted u0) (is-eq price u0))
    u0
    (let (
      (mech-value (/ (* mech-minted price) PRECISION))
    )
    (if (is-eq mech-value u0)
      u0
      (/ (* collateral BPS-DENOM) mech-value)))))

;; Apply a fee in basis points to an amount, returning (net-amount, fee-amount)
(define-private (apply-fee (amount uint) (fee-bps uint))
  (let (
    (fee (/ (* amount fee-bps) BPS-DENOM))
  )
  { net: (- amount fee), fee: fee }))

;; Safe subtraction - returns 0 if b > a
(define-private (safe-sub (a uint) (b uint))
  (if (>= a b) (- a b) u0))

;; Check if oracle data is fresh enough
(define-private (oracle-is-fresh)
  (let (
    (last-update (var-get oracle-last-updated))
    (current-block stacks-block-height)
  )
  (and
    (> last-update u0)
    (<= (- current-block last-update) MAX-ORACLE-AGE))))

;; Mint MECH tokens to a recipient (internal)
(define-private (mint-tokens (recipient principal) (amount uint))
  (let (
    (current-balance (get-balance-of recipient))
    (current-supply  (var-get total-supply))
  )
  (map-set balances recipient (+ current-balance amount))
  (var-set total-supply (+ current-supply amount))
  true))

;; Burn MECH tokens from an account (internal)
(define-private (burn-tokens (account principal) (amount uint))
  (let (
    (current-balance (get-balance-of account))
    (current-supply  (var-get total-supply))
  )
  (asserts! (>= current-balance amount) ERR-INSUFFICIENT-BALANCE)
  (map-set balances account (- current-balance amount))
  (var-set total-supply (safe-sub current-supply amount))
  (ok true)))

;; Transfer MECH tokens between accounts (internal)
(define-private (transfer-tokens (from principal) (to principal) (amount uint))
  (let (
    (from-balance (get-balance-of from))
    (to-balance   (get-balance-of to))
  )
  (asserts! (>= from-balance amount) ERR-INSUFFICIENT-BALANCE)
  (map-set balances from (- from-balance amount))
  (map-set balances to   (+ to-balance amount))
  (ok true)))

;; ============================================================
;; READ-ONLY FUNCTIONS
;; ============================================================

(define-read-only (get-name)
  (ok (var-get index-name)))

(define-read-only (get-symbol)
  (ok (var-get index-symbol)))

(define-read-only (get-decimals)
  (ok (var-get index-decimals)))

(define-read-only (get-total-supply)
  (ok (var-get total-supply)))

(define-read-only (get-supply-cap)
  (ok (var-get supply-cap)))

(define-read-only (get-balance (account principal))
  (ok (get-balance-of account)))

(define-read-only (get-allowance (owner principal) (spender principal))
  (ok (get-allowance-of owner spender)))

(define-read-only (get-oracle-price)
  (ok (var-get oracle-price)))

(define-read-only (get-oracle-info)
  (ok {
    price:        (var-get oracle-price),
    last-updated: (var-get oracle-last-updated),
    provider:     (var-get oracle-provider),
    is-fresh:     (oracle-is-fresh)
  }))

(define-read-only (get-position (account principal))
  (ok (map-get? positions account)))

(define-read-only (get-position-health (account principal))
  (let (
    (pos (map-get? positions account))
    (price (var-get oracle-price))
  )
  (match pos
    position
      (ok {
        collateral:    (get collateral position),
        mech-minted:   (get mech-minted position),
        collat-ratio:  (calc-collat-ratio
                          (get collateral position)
                          (get mech-minted position)
                          price),
        min-ratio:     MIN-COLLAT-RATIO,
        liq-ratio:     LIQ-COLLAT-RATIO,
        is-liquidatable: (< (calc-collat-ratio
                               (get collateral position)
                               (get mech-minted position)
                               price)
                            LIQ-COLLAT-RATIO)
      })
    (err ERR-POSITION-NOT-FOUND))))

(define-read-only (get-contract-stats)
  (ok {
    total-supply:     (var-get total-supply),
    supply-cap:       (var-get supply-cap),
    total-collateral: (var-get total-collateral),
    accumulated-fees: (var-get accumulated-fees),
    oracle-price:     (var-get oracle-price),
    paused:           (var-get contract-paused),
    current-block:    stacks-block-height
  }))

(define-read-only (get-user-rewards (account principal))
  (ok (default-to u0 (map-get? user-rewards account))))

;; Preview how many MECH tokens a given STX amount would mint
(define-read-only (preview-mint (collateral-amount uint) (mech-amount uint))
  (let (
    (price (var-get oracle-price))
    (fee-info (apply-fee collateral-amount MINT-FEE-BPS))
  )
  (if (is-eq price u0)
    (err ERR-ZERO-PRICE)
    (let (
      (ratio (calc-collat-ratio collateral-amount mech-amount price))
    )
    (ok {
      collateral-net:  (get net fee-info),
      mint-fee:        (get fee fee-info),
      collat-ratio:    ratio,
      is-safe:         (>= ratio MIN-COLLAT-RATIO)
    })))))

;; ============================================================
;; ORACLE MANAGEMENT
;; ============================================================

;; Update the index price (callable by authorized oracles)
(define-public (update-price (new-price uint))
  (begin
    (asserts! (or (is-owner) (is-authorized-oracle tx-sender)) ERR-NOT-AUTHORIZED)
    (asserts! (> new-price u0) ERR-ZERO-PRICE)
    (var-set oracle-price new-price)
    (var-set oracle-last-updated stacks-block-height)
    (var-set oracle-provider tx-sender)
    (ok new-price)))

;; Add an authorized oracle provider
(define-public (add-oracle (oracle principal))
  (begin
    (asserts! (is-owner) ERR-NOT-OWNER)
    (map-set authorized-oracles oracle true)
    (ok true)))

;; Remove an oracle provider
(define-public (remove-oracle (oracle principal))
  (begin
    (asserts! (is-owner) ERR-NOT-OWNER)
    (map-delete authorized-oracles oracle)
    (ok true)))

;; ============================================================
;; POSITION MANAGEMENT - MINT & REDEEM
;; ============================================================

;; Open or add to a collateral position and mint MECH tokens.
;; Collateral is supplied as STX. The required collateral is calculated
;; from mech-to-mint, the oracle price, and the minimum collat ratio.
(define-public (mint (mech-to-mint uint))
  (begin
    (asserts! (not-paused) ERR-PAUSED)
    (asserts! (> mech-to-mint u0) ERR-INVALID-AMOUNT)
    (asserts! (oracle-is-fresh) ERR-ORACLE-STALE)
    (let (
      (price       (var-get oracle-price))
      (caller      tx-sender)
    )
    (asserts! (> price u0) ERR-ZERO-PRICE)
    ;; Required collateral = (mech-to-mint * price / PRECISION) * MIN-COLLAT-RATIO / BPS-DENOM
    (let (
      (mech-value-ustx  (/ (* mech-to-mint price) PRECISION))
      (required-collat  (/ (* mech-value-ustx MIN-COLLAT-RATIO) BPS-DENOM))
      (fee-info         (apply-fee required-collat MINT-FEE-BPS))
      (collat-with-fee  (+ required-collat (get fee fee-info)))
      (new-supply       (+ (var-get total-supply) mech-to-mint))
    )
    (asserts! (<= new-supply (var-get supply-cap)) ERR-EXCEEDS-SUPPLY-CAP)
    ;; Transfer collateral STX from caller to contract
    (try! (stx-transfer? collat-with-fee caller (as-contract tx-sender)))
    ;; Update or create position
    (let (
      (existing-pos (default-to
        { collateral: u0, mech-minted: u0, opened-at: stacks-block-height, last-updated: stacks-block-height }
        (map-get? positions caller)))
    )
    (map-set positions caller {
      collateral:   (+ (get collateral existing-pos) required-collat),
      mech-minted:  (+ (get mech-minted existing-pos) mech-to-mint),
      opened-at:    (get opened-at existing-pos),
      last-updated: stacks-block-height
    })
    ;; Update global state
    (var-set total-collateral (+ (var-get total-collateral) required-collat))
    (var-set accumulated-fees (+ (var-get accumulated-fees) (get fee fee-info)))
    ;; Mint MECH tokens to caller
    (mint-tokens caller mech-to-mint)
    (ok {
      mech-minted:       mech-to-mint,
      collateral-locked: required-collat,
      fee-paid:          (get fee fee-info)
    }))))))

;; Redeem MECH tokens and release collateral proportionally
(define-public (redeem (mech-to-redeem uint))
  (begin
    (asserts! (not-paused) ERR-PAUSED)
    (asserts! (> mech-to-redeem u0) ERR-INVALID-AMOUNT)
    (asserts! (oracle-is-fresh) ERR-ORACLE-STALE)
    (let (
      (caller  tx-sender)
      (pos     (unwrap! (map-get? positions caller) ERR-POSITION-NOT-FOUND))
    )
    (asserts! (>= (get mech-minted pos) mech-to-redeem) ERR-INSUFFICIENT-BALANCE)
    (asserts! (>= (get-balance-of caller) mech-to-redeem) ERR-INSUFFICIENT-BALANCE)
    (let (
      (total-minted    (get mech-minted pos))
      (total-collat    (get collateral pos))
      ;; Release collateral proportional to the share being redeemed
      (collat-release  (/ (* total-collat mech-to-redeem) total-minted))
      (fee-info        (apply-fee collat-release REDEEM-FEE-BPS))
      (collat-net      (get net fee-info))
      (new-minted      (- total-minted mech-to-redeem))
      (new-collat      (- total-collat collat-release))
    )
    ;; Burn the MECH tokens first
    (try! (burn-tokens caller mech-to-redeem))
    ;; Update or close position
    (if (is-eq new-minted u0)
      (map-delete positions caller)
      (map-set positions caller {
        collateral:   new-collat,
        mech-minted:  new-minted,
        opened-at:    (get opened-at pos),
        last-updated: stacks-block-height
      }))
    ;; Update global collateral and fees
    (var-set total-collateral (safe-sub (var-get total-collateral) collat-release))
    (var-set accumulated-fees (+ (var-get accumulated-fees) (get fee fee-info)))
    ;; Release net collateral back to caller
    (try! (as-contract (stx-transfer? collat-net tx-sender caller)))
    (ok {
      mech-redeemed:       mech-to-redeem,
      collateral-released: collat-net,
      fee-paid:            (get fee fee-info)
    })))))

;; Add extra collateral to an existing position without minting more MECH
(define-public (add-collateral (amount uint))
  (begin
    (asserts! (not-paused) ERR-PAUSED)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (let (
      (caller tx-sender)
      (pos    (unwrap! (map-get? positions caller) ERR-POSITION-NOT-FOUND))
    )
    (try! (stx-transfer? amount caller (as-contract tx-sender)))
    (map-set positions caller {
      collateral:   (+ (get collateral pos) amount),
      mech-minted:  (get mech-minted pos),
      opened-at:    (get opened-at pos),
      last-updated: stacks-block-height
    })
    (var-set total-collateral (+ (var-get total-collateral) amount))
    (ok { new-collateral: (+ (get collateral pos) amount) }))))

;; Withdraw excess collateral while staying above MIN-COLLAT-RATIO
(define-public (withdraw-collateral (amount uint))
  (begin
    (asserts! (not-paused) ERR-PAUSED)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (asserts! (oracle-is-fresh) ERR-ORACLE-STALE)
    (let (
      (caller tx-sender)
      (pos    (unwrap! (map-get? positions caller) ERR-POSITION-NOT-FOUND))
      (price  (var-get oracle-price))
    )
    (asserts! (> price u0) ERR-ZERO-PRICE)
    (let (
      (new-collat (safe-sub (get collateral pos) amount))
      (new-ratio  (calc-collat-ratio new-collat (get mech-minted pos) price))
    )
    (asserts! (>= new-ratio MIN-COLLAT-RATIO) ERR-BELOW-MIN-COLLAT)
    (asserts! (>= (get collateral pos) amount) ERR-INSUFFICIENT-COLLAT)
    (map-set positions caller {
      collateral:   new-collat,
      mech-minted:  (get mech-minted pos),
      opened-at:    (get opened-at pos),
      last-updated: stacks-block-height
    })
    (var-set total-collateral (safe-sub (var-get total-collateral) amount))
    (try! (as-contract (stx-transfer? amount tx-sender caller)))
    (ok { withdrawn: amount, new-collateral: new-collat, new-ratio: new-ratio })))))

;; ============================================================
;; LIQUIDATION
;; ============================================================

;; Liquidate an undercollateralized position.
;; The liquidator repays mech-to-liquidate MECH tokens and receives
;; the proportional collateral plus a liquidation reward bonus.
(define-public (liquidate (target principal) (mech-to-liquidate uint))
  (begin
    (asserts! (not-paused) ERR-PAUSED)
    (asserts! (oracle-is-fresh) ERR-ORACLE-STALE)
    (asserts! (> mech-to-liquidate u0) ERR-INVALID-AMOUNT)
    (asserts! (not (is-eq tx-sender target)) ERR-SELF-LIQUIDATION)
    (let (
      (liquidator tx-sender)
      (pos        (unwrap! (map-get? positions target) ERR-POSITION-NOT-FOUND))
      (price      (var-get oracle-price))
    )
    (asserts! (> price u0) ERR-ZERO-PRICE)
    (let (
      (collat-ratio (calc-collat-ratio
                       (get collateral pos)
                       (get mech-minted pos)
                       price))
    )
    ;; Position must be below liquidation threshold to be liquidatable
    (asserts! (< collat-ratio LIQ-COLLAT-RATIO) ERR-NOT-LIQUIDATABLE)
    ;; Liquidator must hold enough MECH to cover the liquidation
    (asserts! (>= (get-balance-of liquidator) mech-to-liquidate) ERR-INSUFFICIENT-BALANCE)
    ;; Cap liquidation at the full minted amount
    (let (
      (actual-liq    (if (> mech-to-liquidate (get mech-minted pos))
                       (get mech-minted pos)
                       mech-to-liquidate))
      (total-minted  (get mech-minted pos))
      (total-collat  (get collateral pos))
    )
    (let (
      ;; Proportional collateral for the liquidated portion
      (collat-for-liq  (/ (* total-collat actual-liq) total-minted))
      ;; Reward bonus paid to the liquidator
      (liq-reward      (/ (* collat-for-liq LIQ-REWARD) BPS-DENOM))
      ;; Penalty taken from the position owner's remaining collateral
      (liq-penalty     (/ (* collat-for-liq LIQ-PENALTY) BPS-DENOM))
      (collat-to-liq   (+ collat-for-liq liq-reward))
      (collat-after    (safe-sub total-collat (+ collat-for-liq liq-penalty)))
      (minted-after    (- total-minted actual-liq))
    )
    ;; Burn MECH from liquidator
    (try! (burn-tokens liquidator actual-liq))
    ;; Update or delete the target position
    (if (is-eq minted-after u0)
      (map-delete positions target)
      (map-set positions target {
        collateral:   collat-after,
        mech-minted:  minted-after,
        opened-at:    (get opened-at pos),
        last-updated: stacks-block-height
      }))
    ;; Update global collateral tracker
    (var-set total-collateral
      (safe-sub (var-get total-collateral) (+ collat-for-liq liq-penalty)))
    ;; Accumulate penalty as protocol revenue
    (var-set accumulated-fees (+ (var-get accumulated-fees) liq-penalty))
    ;; Send collateral + reward to liquidator
    (try! (as-contract (stx-transfer? collat-to-liq tx-sender liquidator)))
    (ok {
      liquidated-mech:  actual-liq,
      collat-received:  collat-to-liq,
      reward-earned:    liq-reward,
      penalty-applied:  liq-penalty
    })))))))

;; ============================================================
;; TOKEN TRANSFER FUNCTIONS (SIP-010-like)
;; ============================================================

;; Transfer MECH tokens to another principal
(define-public (transfer (amount uint) (sender principal) (recipient principal) (memo (optional (buff 34))))
  (begin
    (asserts! (not-paused) ERR-PAUSED)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (asserts! (is-eq tx-sender sender) ERR-NOT-AUTHORIZED)
    (asserts! (not (is-eq sender recipient)) ERR-INVALID-AMOUNT)
    (asserts! (>= (get-balance-of sender) amount) ERR-INSUFFICIENT-BALANCE)
    (let (
      (fee-info   (apply-fee amount TRADE-FEE-BPS))
      (net-amount (get net fee-info))
      (fee-amount (get fee fee-info))
    )
    ;; Move net amount to recipient
    (try! (transfer-tokens sender recipient net-amount))
    ;; Burn the fee portion (deflationary mechanic)
    (map-set balances sender (safe-sub (get-balance-of sender) fee-amount))
    (var-set total-supply (safe-sub (var-get total-supply) fee-amount))
    (match memo m (begin (print m) true) true)
    (ok true))))

;; Approve a spender to transfer tokens on behalf of the caller
(define-public (approve (spender principal) (amount uint))
  (begin
    (asserts! (not (is-eq tx-sender spender)) ERR-NOT-AUTHORIZED)
    (map-set allowances { owner: tx-sender, spender: spender } amount)
    (ok true)))

;; Transfer tokens using a pre-approved allowance
(define-public (transfer-from (amount uint) (owner principal) (recipient principal))
  (begin
    (asserts! (not-paused) ERR-PAUSED)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (let (
      (current-allowance (get-allowance-of owner tx-sender))
    )
    (asserts! (>= current-allowance amount) ERR-ALLOWANCE-EXCEEDED)
    (asserts! (>= (get-balance-of owner) amount) ERR-INSUFFICIENT-BALANCE)
    (let (
      (fee-info   (apply-fee amount TRADE-FEE-BPS))
      (net-amount (get net fee-info))
      (fee-amount (get fee fee-info))
    )
    ;; Move net amount to recipient
    (try! (transfer-tokens owner recipient net-amount))
    ;; Burn the fee portion
    (map-set balances owner (safe-sub (get-balance-of owner) fee-amount))
    (var-set total-supply (safe-sub (var-get total-supply) fee-amount))
    ;; Reduce the spender's allowance by the full requested amount
    (map-set allowances { owner: owner, spender: tx-sender }
             (- current-allowance amount))
    (ok true)))))

;; Revoke a previously granted allowance
(define-public (revoke-allowance (spender principal))
  (begin
    (map-delete allowances { owner: tx-sender, spender: spender })
    (ok true)))

;; ============================================================
;; ADMIN FUNCTIONS
;; ============================================================

;; Pause or unpause all user-facing operations
(define-public (set-paused (paused bool))
  (begin
    (asserts! (is-owner) ERR-NOT-OWNER)
    (var-set contract-paused paused)
    (ok paused)))

;; Update the maximum token supply cap
(define-public (set-supply-cap (new-cap uint))
  (begin
    (asserts! (is-owner) ERR-NOT-OWNER)
    (asserts! (>= new-cap (var-get total-supply)) ERR-INVALID-AMOUNT)
    (var-set supply-cap new-cap)
    (ok new-cap)))

;; Withdraw accumulated protocol fees to the contract owner
(define-public (withdraw-fees (amount uint))
  (begin
    (asserts! (is-owner) ERR-NOT-OWNER)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (let (
      (fees (var-get accumulated-fees))
    )
    (asserts! (<= amount fees) ERR-INSUFFICIENT-BALANCE)
    (var-set accumulated-fees (- fees amount))
    (try! (as-contract (stx-transfer? amount tx-sender CONTRACT-OWNER)))
    (ok { withdrawn: amount, remaining-fees: (- fees amount) }))))

;; Update the index display metadata
(define-public (set-index-metadata (new-name (string-ascii 64)) (new-symbol (string-ascii 10)))
  (begin
    (asserts! (is-owner) ERR-NOT-OWNER)
    (var-set index-name new-name)
    (var-set index-symbol new-symbol)
    (ok true)))

;; ============================================================
;; INITIALIZATION
;; ============================================================

;; Bootstrap the contract with a starting oracle price.
;; Can only be called once (when oracle-price is still 0).
(define-public (initialize (initial-price uint))
  (begin
    (asserts! (is-owner) ERR-NOT-OWNER)
    (asserts! (is-eq (var-get oracle-price) u0) ERR-ALREADY-INITIALIZED)
    (asserts! (> initial-price u0) ERR-ZERO-PRICE)
    (var-set oracle-price initial-price)
    (var-set oracle-last-updated stacks-block-height)
    (var-set oracle-provider tx-sender)
    (ok { price: initial-price, initialized-at: stacks-block-height })))
