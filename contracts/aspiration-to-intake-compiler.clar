;; aspiration-to-intake-compiler
;; Maps recipe fantasies to realistic snack graphs

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-invalid-input (err u103))
(define-constant err-unauthorized (err u104))

;; Data Variables
(define-data-var recipe-counter uint u0)
(define-data-var consumption-counter uint u0)
(define-data-var user-counter uint u0)

;; Data Maps
(define-map recipes
  { recipe-id: uint }
  {
    owner: principal,
    name: (string-ascii 64),
    difficulty: uint,
    aspiration-score: uint,
    ingredients-count: uint,
    created-at: uint
  }
)

(define-map recipe-ingredients
  { recipe-id: uint, ingredient-index: uint }
  {
    ingredient-name: (string-ascii 32),
    quantity: uint,
    unit: (string-ascii 16)
  }
)

(define-map consumption-events
  { event-id: uint }
  {
    user: principal,
    item-name: (string-ascii 64),
    was-planned: bool,
    related-recipe-id: (optional uint),
    consumed-at: uint,
    satisfaction-rating: uint
  }
)

(define-map user-profiles
  { user: principal }
  {
    total-planned: uint,
    total-consumed: uint,
    aspiration-ratio: uint,
    snack-preference: uint,
    last-activity: uint
  }
)

(define-map user-recipe-attempts
  { user: principal, recipe-id: uint }
  {
    planned-count: uint,
    completed-count: uint,
    abandoned-count: uint,
    last-attempt: uint
  }
)

(define-map realistic-recommendations
  { user: principal, recommendation-index: uint }
  {
    recommended-item: (string-ascii 64),
    confidence-score: uint,
    based-on-history: bool,
    created-at: uint
  }
)

;; Private Functions
(define-private (calculate-aspiration-ratio (planned uint) (consumed uint))
  (if (is-eq consumed u0)
    u0
    (/ (* planned u100) consumed)
  )
)

(define-public (update-user-stats (user principal) (was-planned bool))
  (begin
    (let
      (
        (current-profile (default-to
          { total-planned: u0, total-consumed: u0, aspiration-ratio: u0, snack-preference: u50, last-activity: u0 }
          (map-get? user-profiles { user: user })
        ))
        (new-planned (if was-planned (+ (get total-planned current-profile) u1) (get total-planned current-profile)))
        (new-consumed (+ (get total-consumed current-profile) u1))
        (new-ratio (calculate-aspiration-ratio new-planned new-consumed))
      )
      (map-set user-profiles
        { user: user }
        {
          total-planned: new-planned,
          total-consumed: new-consumed,
          aspiration-ratio: new-ratio,
          snack-preference: (get snack-preference current-profile),
          last-activity: stacks-block-height
        }
      )
    )
    (ok true)
  )
)

(define-private (increment-recipe-counter)
  (let ((current-count (var-get recipe-counter)))
    (var-set recipe-counter (+ current-count u1))
    current-count
  )
)

(define-private (increment-consumption-counter)
  (let ((current-count (var-get consumption-counter)))
    (var-set consumption-counter (+ current-count u1))
    current-count
  )
)

;; Public Functions
(define-public (register-recipe (name (string-ascii 64)) (difficulty uint) (aspiration-score uint) (ingredients-count uint))
  (let
    (
      (new-recipe-id (increment-recipe-counter))
    )
    (asserts! (and (> difficulty u0) (<= difficulty u10)) err-invalid-input)
    (asserts! (and (> aspiration-score u0) (<= aspiration-score u100)) err-invalid-input)
    (asserts! (> ingredients-count u0) err-invalid-input)
    
    (map-set recipes
      { recipe-id: new-recipe-id }
      {
        owner: tx-sender,
        name: name,
        difficulty: difficulty,
        aspiration-score: aspiration-score,
        ingredients-count: ingredients-count,
        created-at: stacks-block-height
      }
    )
    (ok new-recipe-id)
  )
)

(define-public (add-recipe-ingredient (recipe-id uint) (ingredient-index uint) (ingredient-name (string-ascii 32)) (quantity uint) (unit (string-ascii 16)))
  (let
    (
      (recipe-data (unwrap! (map-get? recipes { recipe-id: recipe-id }) err-not-found))
    )
    (asserts! (is-eq (get owner recipe-data) tx-sender) err-unauthorized)
    (asserts! (< ingredient-index (get ingredients-count recipe-data)) err-invalid-input)
    (asserts! (> quantity u0) err-invalid-input)
    
    (map-set recipe-ingredients
      { recipe-id: recipe-id, ingredient-index: ingredient-index }
      {
        ingredient-name: ingredient-name,
        quantity: quantity,
        unit: unit
      }
    )
    (ok true)
  )
)

(define-public (record-consumption (item-name (string-ascii 64)) (was-planned bool) (related-recipe-id (optional uint)) (satisfaction-rating uint))
  (let
    (
      (event-id (increment-consumption-counter))
    )
    (asserts! (and (>= satisfaction-rating u0) (<= satisfaction-rating u10)) err-invalid-input)
    
    (map-set consumption-events
      { event-id: event-id }
      {
        user: tx-sender,
        item-name: item-name,
        was-planned: was-planned,
        related-recipe-id: related-recipe-id,
        consumed-at: stacks-block-height,
        satisfaction-rating: satisfaction-rating
      }
    )
    
    (unwrap-panic (update-user-stats tx-sender was-planned))
    
    (match related-recipe-id
      recipe-id
        (let
          (
            (attempt-data (default-to
              { planned-count: u0, completed-count: u0, abandoned-count: u0, last-attempt: u0 }
              (map-get? user-recipe-attempts { user: tx-sender, recipe-id: recipe-id })
            ))
          )
          (map-set user-recipe-attempts
            { user: tx-sender, recipe-id: recipe-id }
            {
              planned-count: (get planned-count attempt-data),
              completed-count: (if was-planned (+ (get completed-count attempt-data) u1) (get completed-count attempt-data)),
              abandoned-count: (get abandoned-count attempt-data),
              last-attempt: stacks-block-height
            }
          )
          (ok event-id)
        )
      (ok event-id)
    )
  )
)

(define-public (update-snack-preference (preference-level uint))
  (let
    (
      (current-profile (default-to
        { total-planned: u0, total-consumed: u0, aspiration-ratio: u0, snack-preference: u50, last-activity: u0 }
        (map-get? user-profiles { user: tx-sender })
      ))
    )
    (asserts! (and (>= preference-level u0) (<= preference-level u100)) err-invalid-input)
    
    (map-set user-profiles
      { user: tx-sender }
      (merge current-profile { snack-preference: preference-level, last-activity: stacks-block-height })
    )
    (ok true)
  )
)

(define-public (create-realistic-recommendation (recommendation-index uint) (recommended-item (string-ascii 64)) (confidence-score uint) (based-on-history bool))
  (begin
    (asserts! (and (>= confidence-score u0) (<= confidence-score u100)) err-invalid-input)
    
    (map-set realistic-recommendations
      { user: tx-sender, recommendation-index: recommendation-index }
      {
        recommended-item: recommended-item,
        confidence-score: confidence-score,
        based-on-history: based-on-history,
        created-at: stacks-block-height
      }
    )
    (ok true)
  )
)

;; Read-Only Functions
(define-read-only (get-recipe (recipe-id uint))
  (ok (map-get? recipes { recipe-id: recipe-id }))
)

(define-read-only (get-recipe-ingredient (recipe-id uint) (ingredient-index uint))
  (ok (map-get? recipe-ingredients { recipe-id: recipe-id, ingredient-index: ingredient-index }))
)

(define-read-only (get-consumption-event (event-id uint))
  (ok (map-get? consumption-events { event-id: event-id }))
)

(define-read-only (get-user-profile (user principal))
  (ok (map-get? user-profiles { user: user }))
)

(define-read-only (get-user-recipe-attempts (user principal) (recipe-id uint))
  (ok (map-get? user-recipe-attempts { user: user, recipe-id: recipe-id }))
)

(define-read-only (get-realistic-recommendation (user principal) (recommendation-index uint))
  (ok (map-get? realistic-recommendations { user: user, recommendation-index: recommendation-index }))
)

(define-read-only (get-recipe-counter)
  (ok (var-get recipe-counter))
)

(define-read-only (get-consumption-counter)
  (ok (var-get consumption-counter))
)

(define-read-only (calculate-user-aspiration-ratio (user principal))
  (let
    (
      (profile (unwrap! (map-get? user-profiles { user: user }) err-not-found))
    )
    (ok (get aspiration-ratio profile))
  )
)

(define-read-only (get-recipe-success-rate (user principal) (recipe-id uint))
  (let
    (
      (attempts (unwrap! (map-get? user-recipe-attempts { user: user, recipe-id: recipe-id }) err-not-found))
      (completed (get completed-count attempts))
      (planned (get planned-count attempts))
    )
    (if (is-eq planned u0)
      (ok u0)
      (ok (/ (* completed u100) planned))
    )
  )
)

