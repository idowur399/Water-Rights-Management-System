;; Water Allocation Contract
;; Manages water rights allocation, usage tracking, and permit management

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-INVALID-AMOUNT (err u101))
(define-constant ERR-INSUFFICIENT-ALLOCATION (err u102))
(define-constant ERR-PERMIT-NOT-FOUND (err u103))
(define-constant ERR-PERMIT-EXPIRED (err u104))
(define-constant ERR-INVALID-INPUT (err u105))

;; Data Variables
(define-data-var total-water-supply uint u1000000) ;; Total water supply in acre-feet
(define-data-var allocated-water uint u0) ;; Currently allocated water
(define-data-var permit-counter uint u0) ;; Counter for permit IDs

;; Data Maps
(define-map water-permits
  { permit-id: uint }
  {
    owner: principal,
    allocated-amount: uint,
    used-amount: uint,
    permit-type: (string-ascii 20),
    issue-date: uint,
    expiry-date: uint,
    priority-level: uint,
    location: (string-ascii 50),
    is-active: bool
  }
)

(define-map user-allocations
  { user: principal }
  {
    total-allocated: uint,
    total-used: uint,
    active-permits: (list 10 uint),
    last-usage-date: uint
  }
)

(define-map water-sources
  { source-id: uint }
  {
    name: (string-ascii 50),
    capacity: uint,
    current-level: uint,
    location: (string-ascii 50),
    quality-rating: uint,
    is-active: bool
  }
)

;; Read-only functions
(define-read-only (get-total-supply)
  (var-get total-water-supply)
)

(define-read-only (get-available-water)
  (- (var-get total-water-supply) (var-get allocated-water))
)

(define-read-only (get-permit-details (permit-id uint))
  (map-get? water-permits { permit-id: permit-id })
)

(define-read-only (get-user-allocation (user principal))
  (map-get? user-allocations { user: user })
)

(define-read-only (get-water-source (source-id uint))
  (map-get? water-sources { source-id: source-id })
)

(define-read-only (calculate-allocation-percentage (amount uint))
  (if (> (var-get total-water-supply) u0)
    (/ (* amount u100) (var-get total-water-supply))
    u0
  )
)

;; Private functions
(define-private (is-permit-valid (permit-id uint))
  (match (map-get? water-permits { permit-id: permit-id })
    permit-data
    (and
      (get is-active permit-data)
      (>= block-height (get issue-date permit-data))
      (<= block-height (get expiry-date permit-data))
    )
    false
  )
)

(define-private (update-user-allocation (user principal) (permit-id uint) (amount uint))
  (let ((current-allocation (default-to
    { total-allocated: u0, total-used: u0, active-permits: (list), last-usage-date: u0 }
    (map-get? user-allocations { user: user }))))
    (map-set user-allocations
      { user: user }
      (merge current-allocation {
        total-allocated: (+ (get total-allocated current-allocation) amount),
        active-permits: (unwrap! (as-max-len?
          (append (get active-permits current-allocation) permit-id) u10)
          false),
        last-usage-date: block-height
      })
    )
  )
)

;; Public functions
(define-public (issue-water-permit
  (recipient principal)
  (amount uint)
  (permit-type (string-ascii 20))
  (duration uint)
  (priority-level uint)
  (location (string-ascii 50)))
  (let ((permit-id (+ (var-get permit-counter) u1))
        (available-water (get-available-water)))
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (asserts! (>= available-water amount) ERR-INSUFFICIENT-ALLOCATION)
    (asserts! (<= priority-level u5) ERR-INVALID-INPUT)

    ;; Create the permit
    (map-set water-permits
      { permit-id: permit-id }
      {
        owner: recipient,
        allocated-amount: amount,
        used-amount: u0,
        permit-type: permit-type,
        issue-date: block-height,
        expiry-date: (+ block-height duration),
        priority-level: priority-level,
        location: location,
        is-active: true
      }
    )

    ;; Update counters and allocations
    (var-set permit-counter permit-id)
    (var-set allocated-water (+ (var-get allocated-water) amount))
    (update-user-allocation recipient permit-id amount)

    (ok permit-id)
  )
)

(define-public (record-water-usage (permit-id uint) (usage-amount uint))
  (let ((permit-data (unwrap! (map-get? water-permits { permit-id: permit-id }) ERR-PERMIT-NOT-FOUND)))
    (asserts! (is-eq tx-sender (get owner permit-data)) ERR-NOT-AUTHORIZED)
    (asserts! (is-permit-valid permit-id) ERR-PERMIT-EXPIRED)
    (asserts! (> usage-amount u0) ERR-INVALID-AMOUNT)
    (asserts! (>= (- (get allocated-amount permit-data) (get used-amount permit-data)) usage-amount) ERR-INSUFFICIENT-ALLOCATION)

    ;; Update permit usage
    (map-set water-permits
      { permit-id: permit-id }
      (merge permit-data {
        used-amount: (+ (get used-amount permit-data) usage-amount)
      })
    )

    ;; Update user allocation
    (let ((user-data (unwrap! (map-get? user-allocations { user: tx-sender }) ERR-NOT-AUTHORIZED)))
      (map-set user-allocations
        { user: tx-sender }
        (merge user-data {
          total-used: (+ (get total-used user-data) usage-amount),
          last-usage-date: block-height
        })
      )
    )

    (ok usage-amount)
  )
)

(define-public (revoke-permit (permit-id uint))
  (let ((permit-data (unwrap! (map-get? water-permits { permit-id: permit-id }) ERR-PERMIT-NOT-FOUND)))
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (get is-active permit-data) ERR-PERMIT-EXPIRED)

    ;; Deactivate permit
    (map-set water-permits
      { permit-id: permit-id }
      (merge permit-data { is-active: false })
    )

    ;; Return unused allocation to available supply
    (let ((unused-amount (- (get allocated-amount permit-data) (get used-amount permit-data))))
      (var-set allocated-water (- (var-get allocated-water) unused-amount))
    )

    (ok permit-id)
  )
)

(define-public (add-water-source
  (source-id uint)
  (name (string-ascii 50))
  (capacity uint)
  (location (string-ascii 50))
  (quality-rating uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (> capacity u0) ERR-INVALID-AMOUNT)
    (asserts! (<= quality-rating u10) ERR-INVALID-INPUT)

    (map-set water-sources
      { source-id: source-id }
      {
        name: name,
        capacity: capacity,
        current-level: capacity,
        location: location,
        quality-rating: quality-rating,
        is-active: true
      }
    )

    ;; Add to total supply
    (var-set total-water-supply (+ (var-get total-water-supply) capacity))
    (ok source-id)
  )
)

(define-public (update-water-level (source-id uint) (new-level uint))
  (let ((source-data (unwrap! (map-get? water-sources { source-id: source-id }) ERR-PERMIT-NOT-FOUND)))
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (<= new-level (get capacity source-data)) ERR-INVALID-AMOUNT)

    (map-set water-sources
      { source-id: source-id }
      (merge source-data { current-level: new-level })
    )

    (ok new-level)
  )
)
