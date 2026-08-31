"""Validated request and response contracts for the FastAPI endpoints."""

from typing import List, Literal, Optional

from pydantic import BaseModel, Field


class BaseResponse(BaseModel):
    """Consistent response envelope consumed by the Second Life scripts."""

    success: bool
    message: str
    data: dict = Field(default_factory=dict)
    error_code: Optional[str] = None


class TrolleyReq(BaseModel):
    """Identify the avatar requesting trolley ownership."""

    avatar_uuid: str = Field(min_length=1)
    avatar_name: Optional[str] = "Unknown"


class CartItemAddReq(BaseModel):
    """Request to add a positive quantity of one product to a cart."""

    avatar_uuid: str = Field(min_length=1)
    product_code: str = Field(min_length=1)
    qty: int = Field(default=1, ge=1)


class CartItemModifyReq(BaseModel):
    """Request to decrease or remove one product from a cart."""

    avatar_uuid: str = Field(min_length=1)
    product_code: str = Field(min_length=1)


class CartClearReq(BaseModel):
    """Request to remove every item from an avatar's active cart."""

    avatar_uuid: str = Field(min_length=1)


class CheckoutPreviewReq(BaseModel):
    """Request to lock an active cart and create a checkout preview."""

    avatar_uuid: str = Field(min_length=1)


class CheckoutConfirmReq(BaseModel):
    """Request to confirm payment for the caller's own transaction."""

    avatar_uuid: str = Field(min_length=1)
    transaction_code: str = Field(min_length=1)


class DeliveryConfirmReq(BaseModel):
    """Delivery result reported by the cashier object."""

    transaction_code: str = Field(min_length=1)
    status: Literal["SUCCESS", "FAILED"]
    failed_items: List[str] = Field(default_factory=list)
