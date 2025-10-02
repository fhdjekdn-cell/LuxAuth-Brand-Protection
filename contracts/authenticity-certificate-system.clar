;; Authenticity Certificate System Contract
;; Digital certificates and NFC tag verification for luxury goods authenticity

;; Error constants
(define-constant ERR-NOT-AUTHORIZED (err u200))
(define-constant ERR-CERTIFICATE-NOT-FOUND (err u201))
(define-constant ERR-CERTIFICATE-ALREADY-EXISTS (err u202))
(define-constant ERR-CERTIFICATE-REVOKED (err u203))
(define-constant ERR-INVALID-SIGNATURE (err u204))
(define-constant ERR-ISSUER-NOT-AUTHORIZED (err u205))
(define-constant ERR-NFC-TAG-NOT-FOUND (err u206))
(define-constant ERR-NFC-TAG-ALREADY-BOUND (err u207))
(define-constant ERR-INVALID-PARAMETERS (err u208))
(define-constant ERR-CERTIFICATE-EXPIRED (err u209))

;; Contract constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant MAX-CERTIFICATE-VALIDITY-PERIOD u525600) ;; ~10 years in blocks

;; Certificate types
(define-constant CERT-TYPE-MANUFACTURING u1)
(define-constant CERT-TYPE-AUTHENTICITY u2)
(define-constant CERT-TYPE-QUALITY u3)
(define-constant CERT-TYPE-OWNERSHIP u4)

;; Certificate status
(define-constant STATUS-ACTIVE u1)
(define-constant STATUS-REVOKED u2)
(define-constant STATUS-EXPIRED u3)
(define-constant STATUS-SUSPENDED u4)

;; Data structures
(define-map certificates
  uint
  {
    certificate-id: uint,
    product-id: uint,
    issuer: principal,
    holder: principal,
    certificate-type: uint,
    certificate-hash: (buff 64),
    digital-signature: (buff 65),
    metadata: (string-ascii 512),
    issued-at: uint,
    expires-at: uint,
    status: uint,
    revoked-at: (optional uint),
    revoked-by: (optional principal),
    revocation-reason: (optional (string-ascii 256))
  }
)

(define-map nfc-tags
  (buff 32)
  {
    tag-id: (buff 32),
    certificate-id: uint,
    product-id: uint,
    manufacturer: principal,
    binding-date: uint,
    encryption-key: (buff 32),
    verification-count: uint,
    last-verified: uint,
    active: bool
  }
)

(define-map qr-codes
  (buff 64)
  {
    qr-code-hash: (buff 64),
    certificate-id: uint,
    product-id: uint,
    generated-at: uint,
    scan-count: uint,
    last-scanned: uint,
    expires-at: uint,
    active: bool
  }
)

(define-map authorized-issuers
  principal
  {
    name: (string-ascii 64),
    authorized: bool,
    certificate-types: (list 10 uint),
    authorized-at: uint,
    authorized-by: principal,
    total-issued: uint
  }
)

(define-map certificate-verifications
  { certificate-id: uint, verification-index: uint }
  {
    verifier: principal,
    verification-method: (string-ascii 32),
    verification-result: bool,
    verification-data: (string-ascii 256),
    verified-at: uint,
    location: (optional (string-ascii 128))
  }
)

(define-map certificate-verification-count
  uint
  uint
)

;; Data variables
(define-data-var next-certificate-id uint u1)
(define-data-var total-certificates uint u0)
(define-data-var total-active-certificates uint u0)
(define-data-var contract-paused bool false)

;; Private helper functions
(define-private (is-contract-owner (caller principal))
  (is-eq caller CONTRACT-OWNER)
)

(define-private (is-authorized-issuer (caller principal))
  (match (map-get? authorized-issuers caller)
    issuer-data (get authorized issuer-data)
    false
  )
)

(define-private (can-issue-certificate-type (issuer principal) (cert-type uint))
  (match (map-get? authorized-issuers issuer)
    issuer-data
      (is-some (index-of (get certificate-types issuer-data) cert-type))
    false
  )
)

(define-private (is-certificate-valid (certificate-id uint))
  (match (map-get? certificates certificate-id)
    cert-data
      (and
        (is-eq (get status cert-data) STATUS-ACTIVE)
        (< stacks-block-height (get expires-at cert-data))
      )
    false
  )
)

;; Public functions

;; Authorize certificate issuer (contract owner only)
(define-public (authorize-issuer
  (issuer principal)
  (name (string-ascii 64))
  (certificate-types (list 10 uint))
)
  (begin
    (asserts! (is-contract-owner tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (not (var-get contract-paused)) ERR-NOT-AUTHORIZED)
    (asserts! (> (len certificate-types) u0) ERR-INVALID-PARAMETERS)
    
    (map-set authorized-issuers
      issuer
      {
        name: name,
        authorized: true,
        certificate-types: certificate-types,
        authorized-at: stacks-block-height,
        authorized-by: tx-sender,
        total-issued: u0
      }
    )
    
    (ok true)
  )
)

;; Revoke issuer authorization (contract owner only)
(define-public (revoke-issuer (issuer principal))
  (begin
    (asserts! (is-contract-owner tx-sender) ERR-NOT-AUTHORIZED)
    (match (map-get? authorized-issuers issuer)
      issuer-data
        (begin
          (map-set authorized-issuers
            issuer
            (merge issuer-data { authorized: false })
          )
          (ok true)
        )
      ERR-CERTIFICATE-NOT-FOUND
    )
  )
)

;; Issue a new certificate (authorized issuers only)
(define-public (issue-certificate
  (product-id uint)
  (holder principal)
  (certificate-type uint)
  (metadata (string-ascii 512))
  (validity-period uint)
  (digital-signature (buff 65))
)
  (let
    (
      (certificate-id (var-get next-certificate-id))
      (current-height stacks-block-height)
      (expires-at (+ current-height (if (< validity-period MAX-CERTIFICATE-VALIDITY-PERIOD) validity-period MAX-CERTIFICATE-VALIDITY-PERIOD)))
      (cert-hash (keccak256 (unwrap-panic (to-consensus-buff? product-id))))
    )
    (begin
      (asserts! (not (var-get contract-paused)) ERR-NOT-AUTHORIZED)
      (asserts! (is-authorized-issuer tx-sender) ERR-ISSUER-NOT-AUTHORIZED)
      (asserts! (can-issue-certificate-type tx-sender certificate-type) ERR-NOT-AUTHORIZED)
      (asserts! (> validity-period u0) ERR-INVALID-PARAMETERS)
      
      ;; Create the certificate
      (map-set certificates
        certificate-id
        {
          certificate-id: certificate-id,
          product-id: product-id,
          issuer: tx-sender,
          holder: holder,
          certificate-type: certificate-type,
          certificate-hash: cert-hash,
          digital-signature: digital-signature,
          metadata: metadata,
          issued-at: current-height,
          expires-at: expires-at,
          status: STATUS-ACTIVE,
          revoked-at: none,
          revoked-by: none,
          revocation-reason: none
        }
      )
      
      ;; Initialize verification count
      (map-set certificate-verification-count certificate-id u0)
      
      ;; Update counters
      (var-set next-certificate-id (+ certificate-id u1))
      (var-set total-certificates (+ (var-get total-certificates) u1))
      (var-set total-active-certificates (+ (var-get total-active-certificates) u1))
      
      ;; Update issuer statistics
      (match (map-get? authorized-issuers tx-sender)
        issuer-data
          (map-set authorized-issuers
            tx-sender
            (merge issuer-data { total-issued: (+ (get total-issued issuer-data) u1) })
          )
        false
      )
      
      (ok certificate-id)
    )
  )
)

;; Revoke a certificate (issuer or contract owner only)
(define-public (revoke-certificate
  (certificate-id uint)
  (reason (string-ascii 256))
)
  (match (map-get? certificates certificate-id)
    cert-data
      (begin
        (asserts! (not (var-get contract-paused)) ERR-NOT-AUTHORIZED)
        (asserts! (or
          (is-contract-owner tx-sender)
          (is-eq tx-sender (get issuer cert-data))
        ) ERR-NOT-AUTHORIZED)
        (asserts! (is-eq (get status cert-data) STATUS-ACTIVE) ERR-CERTIFICATE-REVOKED)
        
        (map-set certificates
          certificate-id
          (merge cert-data
            {
              status: STATUS-REVOKED,
              revoked-at: (some stacks-block-height),
              revoked-by: (some tx-sender),
              revocation-reason: (some reason)
            }
          )
        )
        
        (var-set total-active-certificates (- (var-get total-active-certificates) u1))
        
        (ok true)
      )
    ERR-CERTIFICATE-NOT-FOUND
  )
)

;; Bind NFC tag to certificate
(define-public (bind-nfc-tag
  (tag-id (buff 32))
  (certificate-id uint)
  (encryption-key (buff 32))
)
  (match (map-get? certificates certificate-id)
    cert-data
      (begin
        (asserts! (not (var-get contract-paused)) ERR-NOT-AUTHORIZED)
        (asserts! (is-eq tx-sender (get issuer cert-data)) ERR-NOT-AUTHORIZED)
        (asserts! (is-certificate-valid certificate-id) ERR-CERTIFICATE-REVOKED)
        (asserts! (is-none (map-get? nfc-tags tag-id)) ERR-NFC-TAG-ALREADY-BOUND)
        
        (map-set nfc-tags
          tag-id
          {
            tag-id: tag-id,
            certificate-id: certificate-id,
            product-id: (get product-id cert-data),
            manufacturer: (get issuer cert-data),
            binding-date: stacks-block-height,
            encryption-key: encryption-key,
            verification-count: u0,
            last-verified: u0,
            active: true
          }
        )
        
        (ok true)
      )
    ERR-CERTIFICATE-NOT-FOUND
  )
)

;; Verify certificate through NFC tag
(define-public (verify-nfc-tag
  (tag-id (buff 32))
  (verification-data (string-ascii 256))
  (location (optional (string-ascii 128)))
)
  (match (map-get? nfc-tags tag-id)
    tag-data
      (let
        (
          (certificate-id (get certificate-id tag-data))
          (current-verification-count (default-to u0 (map-get? certificate-verification-count certificate-id)))
          (new-verification-count (+ current-verification-count u1))
        )
        (begin
          (asserts! (not (var-get contract-paused)) ERR-NOT-AUTHORIZED)
          (asserts! (get active tag-data) ERR-NFC-TAG-NOT-FOUND)
          (asserts! (is-certificate-valid certificate-id) ERR-CERTIFICATE-REVOKED)
          
          ;; Record verification
          (map-set certificate-verifications
            { certificate-id: certificate-id, verification-index: new-verification-count }
            {
              verifier: tx-sender,
              verification-method: "NFC",
              verification-result: true,
              verification-data: verification-data,
              verified-at: stacks-block-height,
              location: location
            }
          )
          
          ;; Update counters
          (map-set certificate-verification-count certificate-id new-verification-count)
          (map-set nfc-tags
            tag-id
            (merge tag-data
              {
                verification-count: (+ (get verification-count tag-data) u1),
                last-verified: stacks-block-height
              }
            )
          )
          
          (ok certificate-id)
        )
      )
    ERR-NFC-TAG-NOT-FOUND
  )
)

;; Read-only functions

(define-read-only (get-certificate (certificate-id uint))
  (map-get? certificates certificate-id)
)

(define-read-only (get-nfc-tag (tag-id (buff 32)))
  (map-get? nfc-tags tag-id)
)

(define-read-only (get-qr-code (qr-hash (buff 64)))
  (map-get? qr-codes qr-hash)
)

(define-read-only (get-issuer-info (issuer principal))
  (map-get? authorized-issuers issuer)
)

(define-read-only (get-certificate-verification (certificate-id uint) (verification-index uint))
  (map-get? certificate-verifications { certificate-id: certificate-id, verification-index: verification-index })
)

(define-read-only (get-verification-count (certificate-id uint))
  (default-to u0 (map-get? certificate-verification-count certificate-id))
)

(define-read-only (is-certificate-valid-check (certificate-id uint))
  (is-certificate-valid certificate-id)
)

(define-read-only (get-contract-stats)
  {
    total-certificates: (var-get total-certificates),
    total-active-certificates: (var-get total-active-certificates),
    next-certificate-id: (var-get next-certificate-id),
    contract-owner: CONTRACT-OWNER,
    contract-paused: (var-get contract-paused)
  }
)

(define-read-only (is-issuer-authorized (issuer principal))
  (is-authorized-issuer issuer)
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