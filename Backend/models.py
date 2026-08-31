"""Pydantic models that represent database-backed supermarket entities."""

from enum import Enum
from typing import List, Optional

from pydantic import BaseModel, Field


class TrolleyStatus(str, Enum):
    """Allowed lifecycle states for a shopping trolley."""

    AVAILABLE = "AVAILABLE"
    IN_USE = "IN_USE"
    RESERVED = "RESERVED"
    CHECKOUT = "CHECKOUT"
    RETURNING = "RETURNING"


class CartStatus(str, Enum):
    """Allowed lifecycle states for a shopping cart."""

    ACTIVE = "ACTIVE"
    CHECKOUT_LOCKED = "CHECKOUT_LOCKED"
    COMPLETED = "COMPLETED"
    ABANDONED = "ABANDONED"


class TransactionStatus(str, Enum):
    """Allowed lifecycle states for a checkout transaction."""

    OPEN = "OPEN"
    PAID = "PAID"
    DELIVERED = "DELIVERED"
    DELIVERY_FAILED = "DELIVERY_FAILED"
    CANCELLED = "CANCELLED"


class Product(BaseModel):
    """Product metadata used by cart and delivery responses."""

    id: int
    product_code: str
    name: str
    price: int = 0
    inventory_object_name: str


class Trolley(BaseModel):
    """Persisted trolley ownership and lifecycle information."""

    id: int
    trolley_uuid: str
    status: TrolleyStatus = TrolleyStatus.AVAILABLE
    current_avatar_uuid: Optional[str] = None


class CartItem(BaseModel):
    """A product line currently stored in a cart."""

    product_code: str
    name: str
    quantity: int
    price: int


class ShoppingCart(BaseModel):
    """Active or historical cart with its current item lines."""

    id: int
    trolley_uuid: str
    avatar_uuid: str
    status: CartStatus = CartStatus.ACTIVE
    items: List[CartItem] = Field(default_factory=list)


class TransactionItem(BaseModel):
    """Immutable product line copied into a checkout transaction."""

    product_code: str
    name: str
    quantity: int
    price: int
    inventory_object_name: str


class Transaction(BaseModel):
    """Checkout transaction returned to the API and Second Life scripts."""

    id: int
    transaction_code: str
    cart_id: int
    avatar_uuid: str
    trolley_uuid: str
    status: TransactionStatus = TransactionStatus.OPEN
    items: List[TransactionItem] = Field(default_factory=list)
    total_amount: int = 0
    total_quantity: int = 0
