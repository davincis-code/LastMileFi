;; LastMileFi - Synthetic Asset Contract for Micromobility Sector Exposure
;; Allows users to mint synthetic tokens backed by STX collateral, tracking
;; a micromobility sector index. Includes collateral management, liquidation,
;; and price oracle integration.

;; ============================================================
;; CONSTANTS
;; ============================================================

(define-constant CONTRACT-OWNER tx-sender)

;; Error codes
(define-constant ERR-NOT-OWNER             (err u100))
(define-constant ERR-PAUSED                (err u101))
(define-constant ERR-ZERO-AMOUNT           (err u102))
(define-constant ERR-INSUFFICIENT-BALANCE  (err u103))
(define-constant ERR-INSUFFICIENT-COLLAT   (err u104))
(define-constant ERR-VAULT-NOT-FOUND       (err u105))
(define-constant ERR-NOT-VAULT-OWNER       (err u106))
(define-constant ERR-VAULT-HEALTHY         (err u107))
(define-constant ERR-ORACLE-STALE          (err u108))
(define-constant ERR-INVALID-PARAM         (err u109))
(define-constant ERR-ORACLE-NOT-AUTHORIZED (err u110))
(define-constant ERR-BELOW-DUST            (err u111))
(define-constant ERR-TRANSFER-FAILED       (err u112))
(define-constant ERR-ALLOWANCE-EXCEEDED    (err u113))

;; Precision: 6 decimal places (1_000_000 = 1.0)
(define-constant PRECISION u1000000)

;; Collateralization ratio requirements (as basis points, 10000 = 100%)
;; 150% minimum collateral ratio
(define-constant MIN-COLLAT-RATIO u15000)
;; 200% initial collateral ratio required to open a vault
(define-constant INIT-COLLAT-RATIO u20000)
;; Liquidation threshold: below 130% the vault can be liquidated
(define-constant LIQ-COLLAT-RATIO u13000)

;; Liquidation bonus for liquidators (5%)
(define-constant LIQ-BONUS-BPS u500)

;; Stability fee: annualized 200 bps (2%), accrued per block
;; Stacks produces ~1 block per ~10 minutes => ~52560 blocks/year
(define-constant BLOCKS-PER-YEAR u52560)
(define-constant STABILITY-FEE-BPS u200)

;; Minimum vault collateral in micro-STX (10 STX)
(define-constant DUST-THRESHOLD u10000000)

;; Maximum oracle price age in blocks (~1 hour = 6 blocks)
(define-constant MAX-ORACLE-AGE u6)

;; Mint fee in basis points (0.3%)
(define-constant MINT-FEE-BPS u30)

;; Basis point denominator
(define-constant BPS-DENOM u10000)

;; ============================================================
;; DATA VARS
;; ============================================================

;; Protocol pause flag
(define-data-var is-paused bool false)

;; Total synthetic tokens in circulation
(define-data-var total-supply uint u0)

;; Total STX collateral locked in the protocol
(define-data-var total-collateral uint u0)

;; Accumulated protocol fees (in micro-STX)
(define-data-var protocol-fees uint u0)

;; Next vault ID counter
(define-data-var next-vault-id uint u1)

;; Authorized price oracle principal
(define-data-var oracle-principal principal CONTRACT-OWNER)

;; Latest micromobility index price (in micro-STX per 1 synthetic token, PRECISION-scaled)
(define-data-var index-price uint u1000000)

;; Block height of the last oracle update
(define-data-var last-price-update uint u0)

;; ============================================================
;; DATA MAPS
;; ============================================================

;; Synthetic token balances
(define-map balances
  principal
  uint)

;; Allowances for transferFrom
(define-map allowances
  { owner: principal, spender: principal }
  uint)

;; Vault data
(define-map vaults
  uint  ;; vault-id
  {
    owner:           principal,
    collateral:      uint,   ;; micro-STX deposited
    debt:            uint,   ;; synthetic tokens minted (PRECISION-scaled units)
    last-fee-block:  uint    ;; block height of last fee accrual
  })

;; Index of vault IDs by owner (supports up to 20 vaults per user)
(define-map owner-vaults
  principal
  (list 20 uint))

;; ============================================================
;; PRIVATE HELPERS
;; ============================================================

(define-private (is-owner)
  (is-eq tx-sender CONTRACT-OWNER))

(define-private (assert-not-paused)
  (if (var-get is-paused)
    ERR-PAUSED
    (ok true)))

(define-private (get-balance (user principal))
  (default-to u0 (map-get? balances user)))

(define-private (get-allowance (owner principal) (spender principal))
  (default-to u0 (map-get? allowances { owner: owner, spender: spender })))

;; Compute collateral ratio in basis points: (collateral / (debt * price)) * 10000
;; collateral is in micro-STX, debt is in PRECISION units, price is micro-STX per PRECISION unit
(define-private (compute-collat-ratio (collateral uint) (debt uint) (price uint))
  (if (or (is-eq debt u0) (is-eq price u0))
    u999999  ;; infinite ratio when no debt
    ;; ratio = (collateral * BPS-DENOM * PRECISION) / (debt * price)
    (/ (* collateral (* BPS-DENOM PRECISION)) (* debt price))))

;; Accrue stability fee for a vault and return updated debt
;; fee = debt * STABILITY-FEE-BPS * blocks-elapsed / (BLOCKS-PER-YEAR * BPS-DENOM)
(define-private (accrue-fee (debt uint) (last-fee-block uint))
  (let (
    (blocks-elapsed (- stacks-block-height last-fee-block))
    (fee (/ (* debt (* STABILITY-FEE-BPS blocks-elapsed))
            (* BLOCKS-PER-YEAR BPS-DENOM)))
  )
  (+ debt fee)))

;; Safe integer subtraction (floors at 0)
(define-private (safe-sub (a uint) (b uint))
  (if (>= a b) (- a b) u0))

;; Add a vault ID to owner's list (no-op if already at capacity)
(define-private (push-vault-id (owner principal) (vault-id uint))
  (let ((current (default-to (list) (map-get? owner-vaults owner))))
    (map-set owner-vaults owner (unwrap-panic (as-max-len? (append current vault-id) u20)))))

;; ============================================================
;; ORACLE
;; ============================================================

;; Only the authorized oracle can update the price
(define-public (update-price (new-price uint))
  (begin
    (asserts! (is-eq tx-sender (var-get oracle-principal)) ERR-ORACLE-NOT-AUTHORIZED)
    (asserts! (> new-price u0) ERR-INVALID-PARAM)
    (var-set index-price new-price)
    (var-set last-price-update stacks-block-height)
    (ok new-price)))

(define-private (get-fresh-price)
  (let ((price (var-get index-price))
        (age   (safe-sub stacks-block-height (var-get last-price-update))))
    (if (> age MAX-ORACLE-AGE)
      (err u108)
      (ok price))))

;; ============================================================
;; ADMIN FUNCTIONS
;; ============================================================

(define-public (set-paused (paused bool))
  (begin
    (asserts! (is-owner) ERR-NOT-OWNER)
    (var-set is-paused paused)
    (ok paused)))

(define-public (set-oracle (new-oracle principal))
  (begin
    (asserts! (is-owner) ERR-NOT-OWNER)
    (var-set oracle-principal new-oracle)
    (ok new-oracle)))

;; Withdraw accumulated protocol fees to owner
(define-public (withdraw-fees)
  (let ((fees (var-get protocol-fees)))
    (asserts! (is-owner) ERR-NOT-OWNER)
    (asserts! (> fees u0) ERR-ZERO-AMOUNT)
    (var-set protocol-fees u0)
    (as-contract (stx-transfer? fees tx-sender CONTRACT-OWNER))))

;; ============================================================
;; VAULT MANAGEMENT
;; ============================================================

;; Open a new vault by depositing STX collateral and minting synthetic tokens
(define-public (open-vault (collateral-amount uint) (mint-amount uint))
  (let (
    (price      (try! (get-fresh-price)))
    (vault-id   (var-get next-vault-id))
    (mint-fee   (/ (* mint-amount MINT-FEE-BPS) BPS-DENOM))
    (net-minted (safe-sub mint-amount mint-fee))
    (ratio      (compute-collat-ratio collateral-amount mint-amount price))
  )
  (try! (assert-not-paused))
  (asserts! (> collateral-amount DUST-THRESHOLD) ERR-BELOW-DUST)
  (asserts! (> mint-amount u0) ERR-ZERO-AMOUNT)
  (asserts! (>= ratio INIT-COLLAT-RATIO) ERR-INSUFFICIENT-COLLAT)

  ;; Transfer STX collateral into contract
  (try! (stx-transfer? collateral-amount tx-sender (as-contract tx-sender)))

  ;; Record vault
  (map-set vaults vault-id {
    owner:          tx-sender,
    collateral:     collateral-amount,
    debt:           mint-amount,
    last-fee-block: stacks-block-height
  })
  (push-vault-id tx-sender vault-id)
  (var-set next-vault-id (+ vault-id u1))

  ;; Mint synthetic tokens to user (net of mint fee)
  (map-set balances tx-sender (+ (get-balance tx-sender) net-minted))

  ;; Mint fee goes to protocol reserves (tracked as synthetic tokens held by contract)
  (map-set balances (as-contract tx-sender)
    (+ (get-balance (as-contract tx-sender)) mint-fee))

  ;; Update totals
  (var-set total-supply    (+ (var-get total-supply)    mint-amount))
  (var-set total-collateral (+ (var-get total-collateral) collateral-amount))

  (ok vault-id)))

;; Deposit additional STX collateral into an existing vault
(define-public (deposit-collateral (vault-id uint) (amount uint))
  (let (
    (vault (unwrap! (map-get? vaults vault-id) ERR-VAULT-NOT-FOUND))
  )
  (try! (assert-not-paused))
  (asserts! (is-eq tx-sender (get owner vault)) ERR-NOT-VAULT-OWNER)
  (asserts! (> amount u0) ERR-ZERO-AMOUNT)

  (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))

  (map-set vaults vault-id (merge vault {
    collateral: (+ (get collateral vault) amount)
  }))
  (var-set total-collateral (+ (var-get total-collateral) amount))
  (ok true)))

;; Withdraw excess STX collateral from a vault, keeping ratio above MIN-COLLAT-RATIO
(define-public (withdraw-collateral (vault-id uint) (amount uint))
  (let (
    (vault      (unwrap! (map-get? vaults vault-id) ERR-VAULT-NOT-FOUND))
    (price      (try! (get-fresh-price)))
    (accrued-debt (accrue-fee (get debt vault) (get last-fee-block vault)))
    (new-collat (safe-sub (get collateral vault) amount))
    (ratio      (compute-collat-ratio new-collat accrued-debt price))
  )
  (try! (assert-not-paused))
  (asserts! (is-eq tx-sender (get owner vault)) ERR-NOT-VAULT-OWNER)
  (asserts! (> amount u0) ERR-ZERO-AMOUNT)
  (asserts! (>= ratio MIN-COLLAT-RATIO) ERR-INSUFFICIENT-COLLAT)

  (map-set vaults vault-id (merge vault {
    collateral:     new-collat,
    debt:           accrued-debt,
    last-fee-block: stacks-block-height
  }))
  (var-set total-collateral (safe-sub (var-get total-collateral) amount))

  (as-contract (stx-transfer? amount tx-sender (get owner vault)))))

;; Mint additional synthetic tokens against an existing vault
(define-public (mint-synth (vault-id uint) (amount uint))
  (let (
    (vault        (unwrap! (map-get? vaults vault-id) ERR-VAULT-NOT-FOUND))
    (price        (try! (get-fresh-price)))
    (accrued-debt (accrue-fee (get debt vault) (get last-fee-block vault)))
    (new-debt     (+ accrued-debt amount))
    (mint-fee     (/ (* amount MINT-FEE-BPS) BPS-DENOM))
    (net-minted   (safe-sub amount mint-fee))
    (ratio        (compute-collat-ratio (get collateral vault) new-debt price))
  )
  (try! (assert-not-paused))
  (asserts! (is-eq tx-sender (get owner vault)) ERR-NOT-VAULT-OWNER)
  (asserts! (> amount u0) ERR-ZERO-AMOUNT)
  (asserts! (>= ratio MIN-COLLAT-RATIO) ERR-INSUFFICIENT-COLLAT)

  (map-set vaults vault-id (merge vault {
    debt:           new-debt,
    last-fee-block: stacks-block-height
  }))

  (map-set balances tx-sender (+ (get-balance tx-sender) net-minted))
  (map-set balances (as-contract tx-sender)
    (+ (get-balance (as-contract tx-sender)) mint-fee))

  (var-set total-supply (+ (var-get total-supply) amount))
  (ok net-minted)))

;; Repay synthetic tokens to reduce vault debt
(define-public (repay-synth (vault-id uint) (amount uint))
  (let (
    (vault        (unwrap! (map-get? vaults vault-id) ERR-VAULT-NOT-FOUND))
    (accrued-debt (accrue-fee (get debt vault) (get last-fee-block vault)))
    (repay-amt    (if (>= amount accrued-debt) accrued-debt amount))
    (user-bal     (get-balance tx-sender))
  )
  (try! (assert-not-paused))
  (asserts! (is-eq tx-sender (get owner vault)) ERR-NOT-VAULT-OWNER)
  (asserts! (> amount u0) ERR-ZERO-AMOUNT)
  (asserts! (>= user-bal repay-amt) ERR-INSUFFICIENT-BALANCE)

  ;; Burn synthetic tokens from user
  (map-set balances tx-sender (safe-sub user-bal repay-amt))
  (var-set total-supply (safe-sub (var-get total-supply) repay-amt))

  (map-set vaults vault-id (merge vault {
    debt:           (safe-sub accrued-debt repay-amt),
    last-fee-block: stacks-block-height
  }))
  (ok repay-amt)))

;; Close a vault entirely: repay all debt and withdraw all collateral
(define-public (close-vault (vault-id uint))
  (let (
    (vault        (unwrap! (map-get? vaults vault-id) ERR-VAULT-NOT-FOUND))
    (accrued-debt (accrue-fee (get debt vault) (get last-fee-block vault)))
    (user-bal     (get-balance tx-sender))
    (collateral   (get collateral vault))
  )
  (try! (assert-not-paused))
  (asserts! (is-eq tx-sender (get owner vault)) ERR-NOT-VAULT-OWNER)
  (asserts! (>= user-bal accrued-debt) ERR-INSUFFICIENT-BALANCE)

  ;; Burn all debt tokens
  (map-set balances tx-sender (safe-sub user-bal accrued-debt))
  (var-set total-supply (safe-sub (var-get total-supply) accrued-debt))
  (var-set total-collateral (safe-sub (var-get total-collateral) collateral))

  ;; Delete vault
  (map-delete vaults vault-id)

  ;; Return collateral
  (as-contract (stx-transfer? collateral tx-sender (get owner vault)))))

;; ============================================================
;; LIQUIDATION
;; ============================================================

;; Liquidate an undercollateralized vault
;; Liquidator repays some or all of the vault debt and receives collateral + bonus
(define-public (liquidate (vault-id uint) (repay-amount uint))
  (let (
    (vault        (unwrap! (map-get? vaults vault-id) ERR-VAULT-NOT-FOUND))
    (price        (try! (get-fresh-price)))
    (accrued-debt (accrue-fee (get debt vault) (get last-fee-block vault)))
    (ratio        (compute-collat-ratio (get collateral vault) accrued-debt price))
    (liq-bal      (get-balance tx-sender))
    ;; Cap repay at full debt
    (actual-repay (if (>= repay-amount accrued-debt) accrued-debt repay-amount))
    ;; Collateral to seize: repay * price * (1 + bonus) / PRECISION
    (collat-seize (/ (* actual-repay (* price (+ BPS-DENOM LIQ-BONUS-BPS)))
                     (* PRECISION BPS-DENOM)))
    ;; Cap seized collateral at vault collateral
    (actual-seize (if (>= collat-seize (get collateral vault))
                    (get collateral vault)
                    collat-seize))
    (remaining-collat (safe-sub (get collateral vault) actual-seize))
    (remaining-debt   (safe-sub accrued-debt actual-repay))
  )
  (try! (assert-not-paused))
  (asserts! (< ratio LIQ-COLLAT-RATIO) ERR-VAULT-HEALTHY)
  (asserts! (> repay-amount u0) ERR-ZERO-AMOUNT)
  (asserts! (>= liq-bal actual-repay) ERR-INSUFFICIENT-BALANCE)

  ;; Burn repaid synthetic tokens from liquidator
  (map-set balances tx-sender (safe-sub liq-bal actual-repay))
  (var-set total-supply (safe-sub (var-get total-supply) actual-repay))
  (var-set total-collateral (safe-sub (var-get total-collateral) actual-seize))

  ;; Update or delete vault
  (if (is-eq remaining-debt u0)
    (map-delete vaults vault-id)
    (map-set vaults vault-id (merge vault {
      collateral:     remaining-collat,
      debt:           remaining-debt,
      last-fee-block: stacks-block-height
    })))

  ;; Send seized collateral to liquidator
  (as-contract (stx-transfer? actual-seize tx-sender tx-sender))))

;; ============================================================
;; SIP-010-LIKE TOKEN FUNCTIONS
;; ============================================================

(define-public (transfer (amount uint) (sender principal) (recipient principal))
  (begin
    (try! (assert-not-paused))
    (asserts! (is-eq tx-sender sender) ERR-NOT-VAULT-OWNER)
    (asserts! (> amount u0) ERR-ZERO-AMOUNT)
    (asserts! (>= (get-balance sender) amount) ERR-INSUFFICIENT-BALANCE)
    (map-set balances sender    (safe-sub (get-balance sender) amount))
    (map-set balances recipient (+ (get-balance recipient) amount))
    (ok true)))

(define-public (transfer-from (amount uint) (sender principal) (recipient principal))
  (let ((allowance (get-allowance sender tx-sender)))
    (try! (assert-not-paused))
    (asserts! (> amount u0) ERR-ZERO-AMOUNT)
    (asserts! (>= allowance amount) ERR-ALLOWANCE-EXCEEDED)
    (asserts! (>= (get-balance sender) amount) ERR-INSUFFICIENT-BALANCE)
    (map-set allowances { owner: sender, spender: tx-sender }
      (safe-sub allowance amount))
    (map-set balances sender    (safe-sub (get-balance sender) amount))
    (map-set balances recipient (+ (get-balance recipient) amount))
    (ok true)))

(define-public (approve (spender principal) (amount uint))
  (begin
    (asserts! (> amount u0) ERR-ZERO-AMOUNT)
    (map-set allowances { owner: tx-sender, spender: spender } amount)
    (ok true)))

(define-public (revoke-approval (spender principal))
  (begin
    (map-delete allowances { owner: tx-sender, spender: spender })
    (ok true)))

;; ============================================================
;; READ-ONLY FUNCTIONS
;; ============================================================

(define-read-only (get-token-name)
  (ok "LastMileFi Micromobility Synthetic"))

(define-read-only (get-token-symbol)
  (ok "LMF"))

(define-read-only (get-decimals)
  (ok u6))

(define-read-only (get-total-supply)
  (ok (var-get total-supply)))

(define-read-only (get-token-balance (user principal))
  (ok (get-balance user)))

(define-read-only (get-allowance-info (owner principal) (spender principal))
  (ok (get-allowance owner spender)))

(define-read-only (get-index-price)
  (ok (var-get index-price)))

(define-read-only (get-last-price-update)
  (ok (var-get last-price-update)))

(define-read-only (get-vault (vault-id uint))
  (ok (map-get? vaults vault-id)))

(define-read-only (get-vault-ratio (vault-id uint))
  (let (
    (vault (map-get? vaults vault-id))
    (price (var-get index-price))
  )
  (match vault
    v (let ((accrued-debt (accrue-fee (get debt v) (get last-fee-block v))))
        (ok (compute-collat-ratio (get collateral v) accrued-debt price)))
    (err ERR-VAULT-NOT-FOUND))))

(define-read-only (get-owner-vaults (owner principal))
  (ok (default-to (list) (map-get? owner-vaults owner))))

(define-read-only (get-protocol-stats)
  (ok {
    total-supply:     (var-get total-supply),
    total-collateral: (var-get total-collateral),
    protocol-fees:    (var-get protocol-fees),
    index-price:      (var-get index-price),
    is-paused:        (var-get is-paused)
  }))

(define-read-only (get-oracle-principal)
  (ok (var-get oracle-principal)))

(define-read-only (is-vault-liquidatable (vault-id uint))
  (let (
    (vault (map-get? vaults vault-id))
    (price (var-get index-price))
  )
  (match vault
    v (let ((accrued-debt (accrue-fee (get debt v) (get last-fee-block v)))
            (ratio        (compute-collat-ratio (get collateral v) accrued-debt price)))
        (ok (< ratio LIQ-COLLAT-RATIO)))
    (err ERR-VAULT-NOT-FOUND))))

(define-read-only (estimate-mint-output (collateral-amount uint) (mint-amount uint))
  (let (
    (price     (var-get index-price))
    (mint-fee  (/ (* mint-amount MINT-FEE-BPS) BPS-DENOM))
    (net-mint  (safe-sub mint-amount mint-fee))
    (ratio     (compute-collat-ratio collateral-amount mint-amount price))
  )
  (ok {
    gross-minted:  mint-amount,
    mint-fee:      mint-fee,
    net-minted:    net-mint,
    collat-ratio:  ratio,
    is-safe:       (>= ratio INIT-COLLAT-RATIO)
  })))
