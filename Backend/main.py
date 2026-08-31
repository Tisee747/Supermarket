"""FastAPI entry point for trolley, cart, checkout, and delivery workflows."""

import logging
import secrets
from typing import Any

from fastapi import FastAPI, Header, HTTPException, Request
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse

from config import settings
from database import db
from errors import BusinessRuleError
from schemas import (
    BaseResponse,
    CartClearReq,
    CartItemAddReq,
    CartItemModifyReq,
    CheckoutConfirmReq,
    CheckoutPreviewReq,
    DeliveryConfirmReq,
    TrolleyReq,
)


logger = logging.getLogger(__name__)
app = FastAPI(
    title="Supermarket API",
    version="1.0.0",
    description="Backend API for the Second Life supermarket simulation.",
)


def error_payload(message: str, error_code: str) -> dict[str, Any]:
    """Build the stable error envelope expected by the client scripts."""

    return {
        "success": False,
        "message": message,
        "data": {},
        "error_code": error_code,
    }


def check_api_key(x_object_api_key: str) -> None:
    """Reject requests that do not carry the configured object API key."""

    if not secrets.compare_digest(x_object_api_key, settings.api_key):
        raise HTTPException(status_code=401, detail="Invalid API Key")


@app.exception_handler(BusinessRuleError)
async def business_rule_exception_handler(
    _request: Request,
    exc: BusinessRuleError,
) -> JSONResponse:
    """Return a client-safe response for expected business-state failures."""

    return JSONResponse(
        status_code=exc.status_code,
        content=error_payload(exc.message, exc.error_code),
    )


@app.exception_handler(RequestValidationError)
async def validation_exception_handler(
    _request: Request,
    _exc: RequestValidationError,
) -> JSONResponse:
    """Keep malformed request details out of the public API response."""

    return JSONResponse(
        status_code=422,
        content=error_payload(
            "Invalid request payload.",
            "VALIDATION_ERROR",
        ),
    )


@app.exception_handler(HTTPException)
async def http_exception_handler(
    _request: Request,
    exc: HTTPException,
) -> JSONResponse:
    """Normalize authentication and other explicit HTTP errors."""

    message = exc.detail if isinstance(exc.detail, str) else "HTTP request failed."
    return JSONResponse(
        status_code=exc.status_code,
        content=error_payload(message, "HTTP_ERROR"),
    )


@app.exception_handler(Exception)
async def generic_exception_handler(
    _request: Request,
    exc: Exception,
) -> JSONResponse:
    """Log unexpected failures while returning a non-sensitive client message."""

    logger.exception("Unhandled API error: %s", exc)
    return JSONResponse(
        status_code=500,
        content=error_payload(
            "Internal server error.",
            "INTERNAL_SERVER_ERROR",
        ),
    )


@app.get("/health", response_model=BaseResponse)
def health_check() -> BaseResponse:
    """Provide a lightweight process health probe without requiring a DB query."""

    return BaseResponse(success=True, message="OK")


@app.post("/api/trolleys/claim", response_model=BaseResponse)
def trolley_claim(
    req: TrolleyReq,
    x_object_api_key: str = Header(..., alias="X-Object-API-Key"),
    x_secondlife_object_key: str = Header(
        ...,
        alias="X-Secondlife-Object-Key",
    ),
) -> BaseResponse:
    """Claim a trolley and create or resume the avatar's active cart."""

    check_api_key(x_object_api_key)
    db.claim_trolley(x_secondlife_object_key, req.avatar_uuid)
    return BaseResponse(success=True, message="Trolley claimed")


@app.post("/api/trolleys/resume", response_model=BaseResponse)
def trolley_resume(
    req: TrolleyReq,
    x_object_api_key: str = Header(..., alias="X-Object-API-Key"),
    x_secondlife_object_key: str = Header(
        ...,
        alias="X-Secondlife-Object-Key",
    ),
) -> BaseResponse:
    """Resume the same cart after a temporary rider interruption."""

    check_api_key(x_object_api_key)
    db.claim_trolley(x_secondlife_object_key, req.avatar_uuid)
    return BaseResponse(success=True, message="Trolley resumed")


@app.post("/api/trolleys/release", response_model=BaseResponse)
def trolley_release(
    x_object_api_key: str = Header(..., alias="X-Object-API-Key"),
    x_secondlife_object_key: str = Header(
        ...,
        alias="X-Secondlife-Object-Key",
    ),
) -> BaseResponse:
    """Release a trolley and abandon its active cart contents."""

    check_api_key(x_object_api_key)
    db.release_trolley(x_secondlife_object_key)
    return BaseResponse(success=True, message="Trolley released")


@app.post("/api/trolleys/reset", response_model=BaseResponse)
def trolley_reset(
    x_object_api_key: str = Header(..., alias="X-Object-API-Key"),
    x_secondlife_object_key: str = Header(
        ...,
        alias="X-Secondlife-Object-Key",
    ),
) -> BaseResponse:
    """Force the same cleanup path used when a trolley returns home."""

    check_api_key(x_object_api_key)
    db.release_trolley(x_secondlife_object_key)
    return BaseResponse(success=True, message="Trolley reset")


@app.post("/api/carts/items/add", response_model=BaseResponse)
def cart_add(
    req: CartItemAddReq,
    x_object_api_key: str = Header(..., alias="X-Object-API-Key"),
) -> BaseResponse:
    """Add a product quantity to the avatar's active cart."""

    check_api_key(x_object_api_key)
    trolley_uuid = db.add_to_cart(req.avatar_uuid, req.product_code, req.qty)
    return BaseResponse(
        success=True,
        message=f"Added {req.qty} {req.product_code} to cart",
        data={"trolley_uuid": trolley_uuid},
    )


@app.post("/api/carts/items/decrease", response_model=BaseResponse)
def cart_decrease(
    req: CartItemModifyReq,
    x_object_api_key: str = Header(..., alias="X-Object-API-Key"),
) -> BaseResponse:
    """Decrease one product quantity and remove it when quantity reaches zero."""

    check_api_key(x_object_api_key)
    db.decrease_cart_item(req.avatar_uuid, req.product_code)
    return BaseResponse(success=True, message=f"Decreased {req.product_code}")


@app.post("/api/carts/items/remove", response_model=BaseResponse)
def cart_remove(
    req: CartItemModifyReq,
    x_object_api_key: str = Header(..., alias="X-Object-API-Key"),
) -> BaseResponse:
    """Remove one complete product line from the avatar's active cart."""

    check_api_key(x_object_api_key)
    db.remove_cart_item(req.avatar_uuid, req.product_code)
    return BaseResponse(success=True, message=f"Removed {req.product_code}")


@app.post("/api/carts/clear", response_model=BaseResponse)
def cart_clear(
    req: CartClearReq,
    x_object_api_key: str = Header(..., alias="X-Object-API-Key"),
) -> BaseResponse:
    """Delete all item lines from the avatar's active cart."""

    check_api_key(x_object_api_key)
    db.clear_cart(req.avatar_uuid)
    return BaseResponse(success=True, message="Cart cleared")


@app.get("/api/carts/{avatar_uuid}", response_model=BaseResponse)
def get_cart(
    avatar_uuid: str,
    x_object_api_key: str = Header(..., alias="X-Object-API-Key"),
) -> BaseResponse:
    """Return the active cart and its item lines for one avatar."""

    check_api_key(x_object_api_key)
    cart = db.get_active_cart(avatar_uuid)
    if not cart:
        return BaseResponse(success=False, message="Cart empty")
    return BaseResponse(
        success=True,
        message="Cart found",
        data=cart.model_dump(mode="json"),
    )


@app.get("/api/carts/{avatar_uuid}/text", response_model=BaseResponse)
def get_cart_text(
    avatar_uuid: str,
    x_object_api_key: str = Header(..., alias="X-Object-API-Key"),
) -> BaseResponse:
    """Return a compact cart summary formatted for an in-world dialog."""

    check_api_key(x_object_api_key)
    cart = db.get_active_cart(avatar_uuid)
    if not cart or not cart.items:
        return BaseResponse(success=True, message="Cart is empty.")

    lines = [f"{item.name} x{item.quantity}" for item in cart.items]
    lines.append("")
    lines.append(f"Total Items: {sum(item.quantity for item in cart.items)}")
    return BaseResponse(success=True, message="\n".join(lines))


@app.post("/api/checkout/preview", response_model=BaseResponse)
def checkout_preview(
    req: CheckoutPreviewReq,
    x_object_api_key: str = Header(..., alias="X-Object-API-Key"),
) -> BaseResponse:
    """Lock the active cart and return a payment preview."""

    check_api_key(x_object_api_key)
    tx = db.create_transaction(req.avatar_uuid)
    lines = [
        f"{item.name} x{item.quantity} - {item.price}"
        for item in tx.items
    ]
    lines.extend(
        [
            "",
            f"Total item: {tx.total_quantity}",
            f"Total: {tx.total_amount}",
        ]
    )
    return BaseResponse(
        success=True,
        message="\n".join(lines),
        data={
            "transaction_code": tx.transaction_code,
            "total": tx.total_amount,
        },
    )


@app.post("/api/checkout/cancel", response_model=BaseResponse)
def checkout_cancel(
    req: CheckoutPreviewReq,
    x_object_api_key: str = Header(..., alias="X-Object-API-Key"),
) -> BaseResponse:
    """Cancel the avatar's open transaction and reopen its cart."""

    check_api_key(x_object_api_key)
    db.cancel_checkout(req.avatar_uuid)
    return BaseResponse(success=True, message="Checkout cancelled")


@app.post("/api/checkout/free-confirm", response_model=BaseResponse)
def checkout_free_confirm(
    req: CheckoutConfirmReq,
    x_object_api_key: str = Header(..., alias="X-Object-API-Key"),
) -> BaseResponse:
    """Confirm payment and return the items needed for delivery."""

    check_api_key(x_object_api_key)
    tx = db.confirm_checkout(req.transaction_code, req.avatar_uuid)
    items = [
        {
            "product_code": item.product_code,
            "inventory_object_name": item.inventory_object_name,
            "quantity": item.quantity,
        }
        for item in tx.items
    ]
    return BaseResponse(
        success=True,
        message="Checkout successful",
        data={
            "transaction_code": tx.transaction_code,
            "avatar_uuid": tx.avatar_uuid,
            "trolley_uuid": tx.trolley_uuid,
            "items": items,
        },
    )


@app.post("/api/delivery/confirm", response_model=BaseResponse)
def delivery_confirm(
    req: DeliveryConfirmReq,
    x_object_api_key: str = Header(..., alias="X-Object-API-Key"),
) -> BaseResponse:
    """Record delivery success/failure and make the trolley reusable."""

    check_api_key(x_object_api_key)
    db.confirm_delivery(req.transaction_code, req.status)
    return BaseResponse(success=True, message="Delivery confirmed")


if __name__ == "__main__":
    import uvicorn

    uvicorn.run(app, host="0.0.0.0", port=8005)
