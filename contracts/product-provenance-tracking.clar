;; Product Provenance Tracking Contract
;; Track luxury items from manufacturing to retail with immutable provenance records

;; Error constants
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-PRODUCT-NOT-FOUND (err u101))
(define-constant ERR-PRODUCT-ALREADY-EXISTS (err u102))
(define-constant ERR-INVALID-TRANSFER (err u103))
(define-constant ERR-INVALID-STATUS (err u104))
(define-constant ERR-OWNER-REQUIRED (err u105))
(define-constant ERR-MANUFACTURER-ONLY (err u106))
(define-constant ERR-INVALID-RECIPIENT (err u107))

;; Contract constants
(define-constant CONTRACT-OWNER tx-sender)

;; Product status enumeration
(define-constant STATUS-MANUFACTURED u1)
(define-constant STATUS-QUALITY-CHECKED u2)
(define-constant STATUS-IN-TRANSIT u3)
(define-constant STATUS-RECEIVED-DISTRIBUTOR u4)
(define-constant STATUS-IN-RETAIL u5)
(define-constant STATUS-SOLD u6)
(define-constant STATUS-RECALLED u7)

;; Data structures
(define-map products
  uint
  {
    product-id: uint,
    manufacturer: principal,
    brand-name: (string-ascii 64),
    model-name: (string-ascii 64),
    serial-number: (string-ascii 64),
    manufacturing-date: uint,
    manufacturing-location: (string-ascii 128),
    material-composition: (string-ascii 256),
    current-owner: principal,
    current-status: uint,
    created-at: uint,
    last-updated: uint
  }
)

(define-map product-transfers
  { product-id: uint, transfer-index: uint }
  {
    from-owner: principal,
    to-owner: principal,
    transfer-date: uint,
    transfer-location: (string-ascii 128),
    transfer-notes: (string-ascii 256),
    verified: bool
  }
)

(define-map product-transfer-count
  uint
  uint
)

(define-map authorized-manufacturers
  principal
  {
    name: (string-ascii 64),
    authorized: bool,
    authorized-at: uint,
    authorized-by: principal
  }
)

(define-map product-quality-checks
  { product-id: uint, check-index: uint }
  {
    inspector: principal,
    quality-score: uint,
    notes: (string-ascii 256),
    checked-at: uint,
    passed: bool
  }
)

(define-map product-quality-check-count
  uint
  uint
)

;; Data variables
(define-data-var next-product-id uint u1)
(define-data-var total-products uint u0)
(define-data-var contract-paused bool false)

;; Authorization checks
(define-private (is-contract-owner (caller principal))
  (is-eq caller CONTRACT-OWNER)
)

(define-private (is-authorized-manufacturer (caller principal))
  (match (map-get? authorized-manufacturers caller)
    manufacturer-data (get authorized manufacturer-data)
    false
  )
)

(define-private (is-product-owner (product-id uint) (caller principal))
  (match (map-get? products product-id)
    product-data (is-eq caller (get current-owner product-data))
    false
  )
)

(define-private (is-valid-status-transition (current-status uint) (new-status uint))
  (or
    ;; Manufactured -> Quality Checked
    (and (is-eq current-status STATUS-MANUFACTURED) (is-eq new-status STATUS-QUALITY-CHECKED))
    ;; Quality Checked -> In Transit
    (and (is-eq current-status STATUS-QUALITY-CHECKED) (is-eq new-status STATUS-IN-TRANSIT))
    ;; In Transit -> Received by Distributor
    (and (is-eq current-status STATUS-IN-TRANSIT) (is-eq new-status STATUS-RECEIVED-DISTRIBUTOR))
    ;; Received by Distributor -> In Retail
    (and (is-eq current-status STATUS-RECEIVED-DISTRIBUTOR) (is-eq new-status STATUS-IN-RETAIL))
    ;; In Retail -> Sold
    (and (is-eq current-status STATUS-IN-RETAIL) (is-eq new-status STATUS-SOLD))
    ;; Any status -> Recalled (emergency)
    (is-eq new-status STATUS-RECALLED)
  )
)

;; Public functions

;; Authorize a manufacturer (contract owner only)
(define-public (authorize-manufacturer (manufacturer principal) (name (string-ascii 64)))
  (begin
    (asserts! (is-contract-owner tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (not (var-get contract-paused)) ERR-NOT-AUTHORIZED)
    (map-set authorized-manufacturers
      manufacturer
      {
        name: name,
        authorized: true,
        authorized-at: stacks-block-height,
        authorized-by: tx-sender
      }
    )
    (ok true)
  )
)

;; Revoke manufacturer authorization (contract owner only)
(define-public (revoke-manufacturer (manufacturer principal))
  (begin
    (asserts! (is-contract-owner tx-sender) ERR-NOT-AUTHORIZED)
    (match (map-get? authorized-manufacturers manufacturer)
      manufacturer-data
        (begin
          (map-set authorized-manufacturers
            manufacturer
            (merge manufacturer-data { authorized: false })
          )
          (ok true)
        )
      ERR-PRODUCT-NOT-FOUND
    )
  )
)

;; Create a new product (authorized manufacturers only)
(define-public (create-product
  (brand-name (string-ascii 64))
  (model-name (string-ascii 64))
  (serial-number (string-ascii 64))
  (manufacturing-location (string-ascii 128))
  (material-composition (string-ascii 256))
)
  (let
    (
      (product-id (var-get next-product-id))
      (current-height stacks-block-height)
    )
    (begin
      (asserts! (not (var-get contract-paused)) ERR-NOT-AUTHORIZED)
      (asserts! (is-authorized-manufacturer tx-sender) ERR-MANUFACTURER-ONLY)
      
      ;; Create the product record
      (map-set products
        product-id
        {
          product-id: product-id,
          manufacturer: tx-sender,
          brand-name: brand-name,
          model-name: model-name,
          serial-number: serial-number,
          manufacturing-date: current-height,
          manufacturing-location: manufacturing-location,
          material-composition: material-composition,
          current-owner: tx-sender,
          current-status: STATUS-MANUFACTURED,
          created-at: current-height,
          last-updated: current-height
        }
      )
      
      ;; Initialize transfer count
      (map-set product-transfer-count product-id u0)
      
      ;; Initialize quality check count
      (map-set product-quality-check-count product-id u0)
      
      ;; Update counters
      (var-set next-product-id (+ product-id u1))
      (var-set total-products (+ (var-get total-products) u1))
      
      (ok product-id)
    )
  )
)

;; Transfer product ownership
(define-public (transfer-product
  (product-id uint)
  (new-owner principal)
  (transfer-location (string-ascii 128))
  (transfer-notes (string-ascii 256))
)
  (match (map-get? products product-id)
    product-data
      (let
        (
          (current-transfer-count (default-to u0 (map-get? product-transfer-count product-id)))
          (new-transfer-count (+ current-transfer-count u1))
        )
        (begin
          (asserts! (not (var-get contract-paused)) ERR-NOT-AUTHORIZED)
          (asserts! (is-product-owner product-id tx-sender) ERR-NOT-AUTHORIZED)
          (asserts! (not (is-eq new-owner tx-sender)) ERR-INVALID-RECIPIENT)
          (asserts! (not (is-eq (get current-status product-data) STATUS-SOLD)) ERR-INVALID-TRANSFER)
          
          ;; Record the transfer
          (map-set product-transfers
            { product-id: product-id, transfer-index: new-transfer-count }
            {
              from-owner: tx-sender,
              to-owner: new-owner,
              transfer-date: stacks-block-height,
              transfer-location: transfer-location,
              transfer-notes: transfer-notes,
              verified: false
            }
          )
          
          ;; Update product owner
          (map-set products
            product-id
            (merge product-data
              {
                current-owner: new-owner,
                last-updated: stacks-block-height
              }
            )
          )
          
          ;; Update transfer count
          (map-set product-transfer-count product-id new-transfer-count)
          
          (ok new-transfer-count)
        )
      )
    ERR-PRODUCT-NOT-FOUND
  )
)

;; Update product status
(define-public (update-product-status (product-id uint) (new-status uint))
  (match (map-get? products product-id)
    product-data
      (begin
        (asserts! (not (var-get contract-paused)) ERR-NOT-AUTHORIZED)
        (asserts! (is-product-owner product-id tx-sender) ERR-NOT-AUTHORIZED)
        (asserts! (is-valid-status-transition (get current-status product-data) new-status) ERR-INVALID-STATUS)
        
        (map-set products
          product-id
          (merge product-data
            {
              current-status: new-status,
              last-updated: stacks-block-height
            }
          )
        )
        
        (ok true)
      )
    ERR-PRODUCT-NOT-FOUND
  )
)

;; Add quality check record
(define-public (add-quality-check
  (product-id uint)
  (quality-score uint)
  (notes (string-ascii 256))
  (passed bool)
)
  (match (map-get? products product-id)
    product-data
      (let
        (
          (current-check-count (default-to u0 (map-get? product-quality-check-count product-id)))
          (new-check-count (+ current-check-count u1))
        )
        (begin
          (asserts! (not (var-get contract-paused)) ERR-NOT-AUTHORIZED)
          (asserts! (is-authorized-manufacturer tx-sender) ERR-MANUFACTURER-ONLY)
          (asserts! (<= quality-score u100) ERR-INVALID-STATUS) ;; Quality score 0-100
          
          ;; Record the quality check
          (map-set product-quality-checks
            { product-id: product-id, check-index: new-check-count }
            {
              inspector: tx-sender,
              quality-score: quality-score,
              notes: notes,
              checked-at: stacks-block-height,
              passed: passed
            }
          )
          
          ;; Update quality check count
          (map-set product-quality-check-count product-id new-check-count)
          
          ;; Auto-update status if quality check passed
          (if (and passed (is-eq (get current-status product-data) STATUS-MANUFACTURED))
            (map-set products
              product-id
              (merge product-data
                {
                  current-status: STATUS-QUALITY-CHECKED,
                  last-updated: stacks-block-height
                }
              )
            )
            true
          )
          
          (ok new-check-count)
        )
      )
    ERR-PRODUCT-NOT-FOUND
  )
)

;; Read-only functions

(define-read-only (get-product (product-id uint))
  (map-get? products product-id)
)

(define-read-only (get-product-transfer (product-id uint) (transfer-index uint))
  (map-get? product-transfers { product-id: product-id, transfer-index: transfer-index })
)

(define-read-only (get-product-quality-check (product-id uint) (check-index uint))
  (map-get? product-quality-checks { product-id: product-id, check-index: check-index })
)

(define-read-only (get-transfer-count (product-id uint))
  (default-to u0 (map-get? product-transfer-count product-id))
)

(define-read-only (get-quality-check-count (product-id uint))
  (default-to u0 (map-get? product-quality-check-count product-id))
)

(define-read-only (get-manufacturer-info (manufacturer principal))
  (map-get? authorized-manufacturers manufacturer)
)

(define-read-only (get-contract-info)
  {
    total-products: (var-get total-products),
    next-product-id: (var-get next-product-id),
    contract-owner: CONTRACT-OWNER,
    contract-paused: (var-get contract-paused)
  }
)

(define-read-only (is-manufacturer-authorized (manufacturer principal))
  (is-authorized-manufacturer manufacturer)
)

;; Emergency pause function (contract owner only)
(define-public (pause-contract)
  (begin
    (asserts! (is-contract-owner tx-sender) ERR-NOT-AUTHORIZED)
    (var-set contract-paused true)
    (ok true)
  )
)

(define-public (unpause-contract)
  (begin
    (asserts! (is-contract-owner tx-sender) ERR-NOT-AUTHORIZED)
    (var-set contract-paused false)
    (ok true)
  )
)