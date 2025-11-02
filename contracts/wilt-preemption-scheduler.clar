;; wilt-preemption-scheduler
;; Consumes perishables in a topologically sorted menu

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-not-found (err u201))
(define-constant err-already-exists (err u202))
(define-constant err-invalid-input (err u203))
(define-constant err-unauthorized (err u204))
(define-constant err-expired (err u205))
(define-constant err-already-consumed (err u206))

(define-constant status-fresh u0)
(define-constant status-expiring-soon u1)
(define-constant status-expired u2)
(define-constant status-consumed u3)

(define-constant priority-urgent u3)
(define-constant priority-high u2)
(define-constant priority-medium u1)
(define-constant priority-low u0)

;; Data Variables
(define-data-var item-counter uint u0)
(define-data-var schedule-counter uint u0)
(define-data-var alert-threshold uint u72) ;; approximately 3 days in blocks (assuming 10 min blocks)

;; Data Maps
(define-map perishable-items
  { item-id: uint }
  {
    owner: principal,
    name: (string-ascii 64),
    category: (string-ascii 32),
    purchase-block: uint,
    expiration-block: uint,
    status: uint,
    quantity: uint,
    priority: uint
  }
)

(define-map item-dependencies
  { item-id: uint, dependency-index: uint }
  {
    depends-on-item-id: uint,
    dependency-type: (string-ascii 32)
  }
)

(define-map consumption-records
  { item-id: uint }
  {
    consumed-by: principal,
    consumed-at: uint,
    was-expired: bool,
    notes: (string-ascii 128)
  }
)

(define-map user-inventories
  { user: principal }
  {
    total-items: uint,
    active-items: uint,
    consumed-items: uint,
    expired-items: uint,
    waste-ratio: uint
  }
)

(define-map scheduled-meals
  { schedule-id: uint }
  {
    user: principal,
    item-id: uint,
    scheduled-block: uint,
    priority-score: uint,
    is-completed: bool,
    created-at: uint
  }
)

(define-map expiration-alerts
  { user: principal, item-id: uint }
  {
    alert-level: uint,
    blocks-until-expiration: uint,
    notified-at: uint,
    is-acknowledged: bool
  }
)

;; Private Functions
(define-private (calculate-priority (expiration-block uint))
  (let
    (
      (blocks-remaining (if (> expiration-block stacks-block-height) (- expiration-block stacks-block-height) u0))
      (threshold (var-get alert-threshold))
    )
    (if (<= blocks-remaining (/ threshold u3))
      priority-urgent
      (if (<= blocks-remaining threshold)
        priority-high
        (if (<= blocks-remaining (* threshold u2))
          priority-medium
          priority-low
        )
      )
    )
  )
)

(define-private (calculate-status (expiration-block uint) (current-status uint))
  (if (is-eq current-status status-consumed)
    status-consumed
    (let
      (
        (blocks-remaining (if (> expiration-block stacks-block-height) (- expiration-block stacks-block-height) u0))
        (threshold (var-get alert-threshold))
      )
      (if (is-eq blocks-remaining u0)
        status-expired
        (if (<= blocks-remaining threshold)
          status-expiring-soon
          status-fresh
        )
      )
    )
  )
)

(define-public (update-user-inventory (user principal) (is-consumed bool) (was-expired bool))
  (begin
    (let
      (
        (current-inventory (default-to
          { total-items: u0, active-items: u0, consumed-items: u0, expired-items: u0, waste-ratio: u0 }
          (map-get? user-inventories { user: user })
        ))
        (new-active (if is-consumed (- (get active-items current-inventory) u1) (get active-items current-inventory)))
        (new-consumed (if (and is-consumed (not was-expired)) (+ (get consumed-items current-inventory) u1) (get consumed-items current-inventory)))
        (new-expired (if (and is-consumed was-expired) (+ (get expired-items current-inventory) u1) (get expired-items current-inventory)))
        (total (get total-items current-inventory))
        (new-waste-ratio (if (is-eq total u0) u0 (/ (* new-expired u100) total)))
      )
      (map-set user-inventories
        { user: user }
        {
          total-items: total,
          active-items: new-active,
          consumed-items: new-consumed,
          expired-items: new-expired,
          waste-ratio: new-waste-ratio
        }
      )
    )
    (ok true)
  )
)

(define-private (increment-item-counter)
  (let ((current-count (var-get item-counter)))
    (var-set item-counter (+ current-count u1))
    current-count
  )
)

(define-private (increment-schedule-counter)
  (let ((current-count (var-get schedule-counter)))
    (var-set schedule-counter (+ current-count u1))
    current-count
  )
)

;; Public Functions
(define-public (register-perishable (name (string-ascii 64)) (category (string-ascii 32)) (expiration-block uint) (quantity uint))
  (let
    (
      (new-item-id (increment-item-counter))
      (calculated-priority (calculate-priority expiration-block))
      (calculated-status (calculate-status expiration-block status-fresh))
    )
    (asserts! (> expiration-block stacks-block-height) err-invalid-input)
    (asserts! (> quantity u0) err-invalid-input)
    
    (map-set perishable-items
      { item-id: new-item-id }
      {
        owner: tx-sender,
        name: name,
        category: category,
        purchase-block: stacks-block-height,
        expiration-block: expiration-block,
        status: calculated-status,
        quantity: quantity,
        priority: calculated-priority
      }
    )
    
    (let
      (
        (current-inventory (default-to
          { total-items: u0, active-items: u0, consumed-items: u0, expired-items: u0, waste-ratio: u0 }
          (map-get? user-inventories { user: tx-sender })
        ))
      )
      (map-set user-inventories
        { user: tx-sender }
        (merge current-inventory 
          { 
            total-items: (+ (get total-items current-inventory) u1),
            active-items: (+ (get active-items current-inventory) u1)
          }
        )
      )
    )
    
    (ok new-item-id)
  )
)

(define-public (add-item-dependency (item-id uint) (dependency-index uint) (depends-on-item-id uint) (dependency-type (string-ascii 32)))
  (let
    (
      (item-data (unwrap! (map-get? perishable-items { item-id: item-id }) err-not-found))
      (dependency-data (unwrap! (map-get? perishable-items { item-id: depends-on-item-id }) err-not-found))
    )
    (asserts! (is-eq (get owner item-data) tx-sender) err-unauthorized)
    
    (map-set item-dependencies
      { item-id: item-id, dependency-index: dependency-index }
      {
        depends-on-item-id: depends-on-item-id,
        dependency-type: dependency-type
      }
    )
    (ok true)
  )
)

(define-public (consume-item (item-id uint) (notes (string-ascii 128)))
  (let
    (
      (item-data (unwrap! (map-get? perishable-items { item-id: item-id }) err-not-found))
      (current-status (get status item-data))
      (is-expired (>= stacks-block-height (get expiration-block item-data)))
    )
    (asserts! (is-eq (get owner item-data) tx-sender) err-unauthorized)
    (asserts! (not (is-eq current-status status-consumed)) err-already-consumed)
    
    (map-set perishable-items
      { item-id: item-id }
      (merge item-data { status: status-consumed })
    )
    
    (map-set consumption-records
      { item-id: item-id }
      {
        consumed-by: tx-sender,
        consumed-at: stacks-block-height,
        was-expired: is-expired,
        notes: notes
      }
    )
    
    (unwrap-panic (update-user-inventory tx-sender true is-expired))
    (ok true)
  )
)

(define-public (create-meal-schedule (item-id uint) (scheduled-block uint))
  (let
    (
      (item-data (unwrap! (map-get? perishable-items { item-id: item-id }) err-not-found))
      (schedule-id (increment-schedule-counter))
      (priority-score (get priority item-data))
    )
    (asserts! (is-eq (get owner item-data) tx-sender) err-unauthorized)
    (asserts! (>= scheduled-block stacks-block-height) err-invalid-input)
    (asserts! (< scheduled-block (get expiration-block item-data)) err-invalid-input)
    
    (map-set scheduled-meals
      { schedule-id: schedule-id }
      {
        user: tx-sender,
        item-id: item-id,
        scheduled-block: scheduled-block,
        priority-score: priority-score,
        is-completed: false,
        created-at: stacks-block-height
      }
    )
    (ok schedule-id)
  )
)

(define-public (update-item-status (item-id uint))
  (let
    (
      (item-data (unwrap! (map-get? perishable-items { item-id: item-id }) err-not-found))
      (new-status (calculate-status (get expiration-block item-data) (get status item-data)))
      (new-priority (calculate-priority (get expiration-block item-data)))
    )
    (asserts! (is-eq (get owner item-data) tx-sender) err-unauthorized)
    
    (map-set perishable-items
      { item-id: item-id }
      (merge item-data { status: new-status, priority: new-priority })
    )
    (ok true)
  )
)

(define-public (acknowledge-alert (item-id uint))
  (let
    (
      (alert-data (unwrap! (map-get? expiration-alerts { user: tx-sender, item-id: item-id }) err-not-found))
    )
    (map-set expiration-alerts
      { user: tx-sender, item-id: item-id }
      (merge alert-data { is-acknowledged: true })
    )
    (ok true)
  )
)

(define-public (create-expiration-alert (item-id uint))
  (let
    (
      (item-data (unwrap! (map-get? perishable-items { item-id: item-id }) err-not-found))
      (blocks-remaining (if (> (get expiration-block item-data) stacks-block-height)
                          (- (get expiration-block item-data) stacks-block-height)
                          u0))
      (alert-level (if (<= blocks-remaining (/ (var-get alert-threshold) u3))
                     priority-urgent
                     (if (<= blocks-remaining (var-get alert-threshold))
                       priority-high
                       priority-medium)))
    )
    (asserts! (is-eq (get owner item-data) tx-sender) err-unauthorized)
    
    (map-set expiration-alerts
      { user: tx-sender, item-id: item-id }
      {
        alert-level: alert-level,
        blocks-until-expiration: blocks-remaining,
        notified-at: stacks-block-height,
        is-acknowledged: false
      }
    )
    (ok true)
  )
)

;; Read-Only Functions
(define-read-only (get-perishable-item (item-id uint))
  (ok (map-get? perishable-items { item-id: item-id }))
)

(define-read-only (get-item-dependency (item-id uint) (dependency-index uint))
  (ok (map-get? item-dependencies { item-id: item-id, dependency-index: dependency-index }))
)

(define-read-only (get-consumption-record (item-id uint))
  (ok (map-get? consumption-records { item-id: item-id }))
)

(define-read-only (get-user-inventory (user principal))
  (ok (map-get? user-inventories { user: user }))
)

(define-read-only (get-scheduled-meal (schedule-id uint))
  (ok (map-get? scheduled-meals { schedule-id: schedule-id }))
)

(define-read-only (get-expiration-alert (user principal) (item-id uint))
  (ok (map-get? expiration-alerts { user: user, item-id: item-id }))
)

(define-read-only (get-item-counter)
  (ok (var-get item-counter))
)

(define-read-only (get-schedule-counter)
  (ok (var-get schedule-counter))
)

(define-read-only (get-alert-threshold)
  (ok (var-get alert-threshold))
)

(define-read-only (calculate-blocks-until-expiration (item-id uint))
  (let
    (
      (item-data (unwrap! (map-get? perishable-items { item-id: item-id }) err-not-found))
      (expiration (get expiration-block item-data))
    )
    (if (> expiration stacks-block-height)
      (ok (- expiration stacks-block-height))
      (ok u0)
    )
  )
)

(define-read-only (get-user-waste-ratio (user principal))
  (let
    (
      (inventory (unwrap! (map-get? user-inventories { user: user }) err-not-found))
    )
    (ok (get waste-ratio inventory))
  )
)

(define-read-only (should-consume-urgently (item-id uint))
  (let
    (
      (item-data (unwrap! (map-get? perishable-items { item-id: item-id }) err-not-found))
    )
    (ok (is-eq (get priority item-data) priority-urgent))
  )
)

