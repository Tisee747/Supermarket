"""Application-level exceptions that can be safely returned by the HTTP API."""


class BusinessRuleError(Exception):
    """Represent a rejected request caused by valid but unusable business state."""

    def __init__(
        self,
        message: str,
        *,
        error_code: str = "BAD_REQUEST",
        status_code: int = 400,
    ) -> None:
        """Store the safe client message and its HTTP response mapping."""

        super().__init__(message)
        self.message = message
        self.error_code = error_code
        self.status_code = status_code
