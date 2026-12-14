"""Kesalahan aplikasi yang dipetakan ke respons HTTP (bagian 13.5 dokumen)."""


class AppError(Exception):
    status = 400
    code = "BAD_REQUEST"

    def __init__(self, message="Permintaan tidak valid", code=None, details=None):
        super().__init__(message)
        self.message = message
        if code:
            self.code = code
        self.details = details


class ValidationError(AppError):
    status = 400
    code = "VALIDATION_ERROR"


class Unauthorized(AppError):
    status = 401
    code = "UNAUTHORIZED"


class Forbidden(AppError):
    status = 403
    code = "FORBIDDEN"


class NotFound(AppError):
    status = 404
    code = "NOT_FOUND"


class Conflict(AppError):
    status = 409
    code = "CONFLICT"


class QuotaFull(Conflict):
    code = "QUOTA_FULL"


class DuplicateActiveTicket(Conflict):
    code = "DUPLICATE_ACTIVE_TICKET"


class InvalidTransition(Conflict):
    code = "INVALID_TRANSITION"


class IdempotencyInProgress(Conflict):
    code = "IDEMPOTENCY_IN_PROGRESS"


class IdempotencyKeyReuse(AppError):
    status = 422
    code = "IDEMPOTENCY_KEY_REUSE"
