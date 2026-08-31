"""Transactional MySQL access for trolley, cart, checkout, and delivery flows."""

import logging
import uuid
from threading import Lock
from typing import Optional

from mysql.connector import pooling

from config import settings
from errors import BusinessRuleError
from models import (
    CartItem,
    ShoppingCart,
    Transaction,
    TransactionItem,
    TransactionStatus,
)

logger = logging.getLogger(__name__)


class Database:
    """Provide short-lived pooled connections for each business operation."""

    def __init__(self):
        """Initialize a lazy connection pool without contacting MySQL."""

        # Delay the first database connection so /health can start independently.
        self._pool = None
        self._pool_lock = Lock()

    def _get_conn(self):
        """Create the shared pool once, then borrow one connection per request."""

        if self._pool is None:
            with self._pool_lock:
                if self._pool is None:
                    self._pool = pooling.MySQLConnectionPool(
                        pool_name="supermarket_pool",
                        pool_size=settings.db_pool_size,
                        host=settings.db_host,
                        port=settings.db_port,
                        user=settings.db_user,
                        password=settings.db_password,
                        database=settings.db_name,
                        autocommit=False,
                    )

        return self._pool.get_connection()

    def claim_trolley(self, trolley_uuid: str, avatar_uuid: str):
        """Claim a trolley and create or move the avatar's active cart."""

        conn = self._get_conn()
        cursor = None

        try:
            cursor = conn.cursor(dictionary=True)

            cursor.execute(
                """
                SELECT
                    status,
                    current_avatar_uuid
                FROM trolleys
                WHERE trolley_uuid = %s
                FOR UPDATE
                """,
                (trolley_uuid,),
            )
            trolley = cursor.fetchone()

            if trolley is None:
                cursor.execute(
                    """
                    INSERT INTO trolleys (
                        trolley_uuid,
                        status,
                        current_avatar_uuid
                    )
                    VALUES (%s, 'IN_USE', %s)
                    """,
                    (trolley_uuid, avatar_uuid),
                )

            else:
                trolley_status = trolley["status"]
                current_owner = trolley["current_avatar_uuid"]

                can_claim = (
                    trolley_status in ("AVAILABLE", "RESERVED")
                    or current_owner == avatar_uuid
                )

                if not can_claim:
                    raise BusinessRuleError(
                        "Trolley is in use by someone else."
                    )

                cursor.execute(
                    """
                    UPDATE trolleys
                    SET
                        status = 'IN_USE',
                        current_avatar_uuid = %s
                    WHERE trolley_uuid = %s
                    """,
                    (avatar_uuid, trolley_uuid),
                )

            cursor.execute(
                """
                SELECT id
                FROM shopping_carts
                WHERE avatar_uuid = %s
                  AND status = 'ACTIVE'
                FOR UPDATE
                """,
                (avatar_uuid,),
            )
            cart = cursor.fetchone()

            if cart is None:
                cursor.execute(
                    """
                    INSERT INTO shopping_carts (
                        trolley_uuid,
                        avatar_uuid,
                        status
                    )
                    VALUES (%s, %s, 'ACTIVE')
                    """,
                    (trolley_uuid, avatar_uuid),
                )

            else:
                cursor.execute(
                    """
                    UPDATE shopping_carts
                    SET trolley_uuid = %s
                    WHERE id = %s
                    """,
                    (trolley_uuid, cart["id"]),
                )

            conn.commit()

        except Exception as exc:
            conn.rollback()
            logger.exception("Error claim_trolley: %s", exc)
            raise

        finally:
            if cursor is not None:
                cursor.close()

            conn.close()

    def release_trolley(self, trolley_uuid: str):
        """Empty active carts for a trolley and return the trolley to inventory."""

        conn = self._get_conn()
        cursor = None

        try:
            cursor = conn.cursor(dictionary=True)

            cursor.execute(
                """
                SELECT id
                FROM shopping_carts
                WHERE trolley_uuid = %s
                  AND status = 'ACTIVE'
                FOR UPDATE
                """,
                (trolley_uuid,),
            )
            active_carts = cursor.fetchall()

            for cart in active_carts:
                cursor.execute(
                    """
                    DELETE FROM cart_items
                    WHERE cart_id = %s
                    """,
                    (cart["id"],),
                )

            cursor.execute(
                """
                UPDATE shopping_carts
                SET status = 'ABANDONED'
                WHERE trolley_uuid = %s
                  AND status = 'ACTIVE'
                """,
                (trolley_uuid,),
            )

            cursor.execute(
                """
                UPDATE trolleys
                SET
                    status = 'AVAILABLE',
                    current_avatar_uuid = NULL
                WHERE trolley_uuid = %s
                """,
                (trolley_uuid,),
            )

            conn.commit()

        except Exception as exc:
            conn.rollback()
            logger.exception("Error release_trolley: %s", exc)
            raise

        finally:
            if cursor is not None:
                cursor.close()

            conn.close()

    def get_active_cart(
        self,
        avatar_uuid: str,
    ) -> Optional[ShoppingCart]:
        """Load one avatar's active cart together with its sorted item lines."""

        conn = self._get_conn()
        cursor = None

        try:
            cursor = conn.cursor(dictionary=True)

            cursor.execute(
                """
                SELECT
                    id,
                    trolley_uuid,
                    avatar_uuid,
                    status
                FROM shopping_carts
                WHERE avatar_uuid = %s
                  AND status = 'ACTIVE'
                """,
                (avatar_uuid,),
            )
            cart_row = cursor.fetchone()

            if not cart_row:
                return None

            cart = ShoppingCart(
                id=cart_row["id"],
                trolley_uuid=cart_row["trolley_uuid"],
                avatar_uuid=cart_row["avatar_uuid"],
                status=cart_row["status"],
            )

            cursor.execute(
                """
                SELECT
                    ci.product_code,
                    p.name,
                    ci.quantity,
                    ci.price
                FROM cart_items ci
                JOIN products p
                  ON ci.product_code = p.product_code
                WHERE ci.cart_id = %s
                ORDER BY p.name ASC
                """,
                (cart.id,),
            )
            items = cursor.fetchall()

            for row in items:
                cart.items.append(
                    CartItem(
                        product_code=row["product_code"],
                        name=row["name"],
                        quantity=row["quantity"],
                        price=row["price"],
                    )
                )

            return cart

        except Exception as exc:
            logger.exception("Error get_active_cart: %s", exc)
            raise

        finally:
            if cursor is not None:
                cursor.close()

            conn.close()

    def add_to_cart(
        self,
        avatar_uuid: str,
        product_code: str,
        qty: int,
    ) -> str:
        """Add quantity atomically while enforcing configured cart limits."""

        conn = self._get_conn()
        cursor = None

        try:
            cursor = conn.cursor(dictionary=True)

            if qty < 1 or qty > settings.max_qty_per_item:
                raise BusinessRuleError(
                    f"Quantity must be between 1 and {settings.max_qty_per_item}."
                )

            cursor.execute(
                """
                SELECT
                    id,
                    trolley_uuid
                FROM shopping_carts
                WHERE avatar_uuid = %s
                  AND status = 'ACTIVE'
                FOR UPDATE
                """,
                (avatar_uuid,),
            )
            cart = cursor.fetchone()

            if not cart:
                raise BusinessRuleError("No active cart found")

            cursor.execute(
                """
                SELECT
                    product_code,
                    price
                FROM products
                WHERE product_code = %s
                """,
                (product_code,),
            )
            product = cursor.fetchone()

            if not product:
                raise BusinessRuleError("Product not found")

            cursor.execute(
                """
                SELECT COALESCE(SUM(quantity), 0) AS total_quantity
                FROM cart_items
                WHERE cart_id = %s
                """,
                (cart["id"],),
            )
            current_total = cursor.fetchone()["total_quantity"]
            if current_total + qty > settings.max_cart_items:
                raise BusinessRuleError(
                    f"Cart cannot contain more than {settings.max_cart_items} items."
                )

            cursor.execute(
                """
                SELECT
                    id,
                    quantity
                FROM cart_items
                WHERE cart_id = %s
                  AND product_code = %s
                FOR UPDATE
                """,
                (cart["id"], product_code),
            )
            existing = cursor.fetchone()

            if existing:
                cursor.execute(
                    """
                    UPDATE cart_items
                    SET quantity = quantity + %s
                    WHERE id = %s
                    """,
                    (qty, existing["id"]),
                )

            else:
                cursor.execute(
                    """
                    INSERT INTO cart_items (
                        cart_id,
                        product_code,
                        quantity,
                        price
                    )
                    VALUES (%s, %s, %s, %s)
                    """,
                    (
                        cart["id"],
                        product_code,
                        qty,
                        product["price"],
                    ),
                )

            conn.commit()

            return cart["trolley_uuid"]

        except Exception as exc:
            conn.rollback()
            logger.exception("Error add_to_cart: %s", exc)
            raise

        finally:
            if cursor is not None:
                cursor.close()

            conn.close()

    def decrease_cart_item(
        self,
        avatar_uuid: str,
        product_code: str,
    ):
        """Decrease one cart line by one and delete it when it reaches zero."""

        conn = self._get_conn()
        cursor = None

        try:
            cursor = conn.cursor(dictionary=True)

            cursor.execute(
                """
                SELECT id
                FROM shopping_carts
                WHERE avatar_uuid = %s
                  AND status = 'ACTIVE'
                FOR UPDATE
                """,
                (avatar_uuid,),
            )
            cart = cursor.fetchone()

            if not cart:
                raise BusinessRuleError("No active cart found")

            cursor.execute(
                """
                SELECT
                    id,
                    quantity
                FROM cart_items
                WHERE cart_id = %s
                  AND product_code = %s
                FOR UPDATE
                """,
                (cart["id"], product_code),
            )
            existing = cursor.fetchone()

            if not existing:
                raise BusinessRuleError("Product is not in cart")

            if existing["quantity"] > 1:
                cursor.execute(
                    """
                    UPDATE cart_items
                    SET quantity = quantity - 1
                    WHERE id = %s
                    """,
                    (existing["id"],),
                )

            else:
                cursor.execute(
                    """
                    DELETE FROM cart_items
                    WHERE id = %s
                    """,
                    (existing["id"],),
                )

            conn.commit()

        except Exception as exc:
            conn.rollback()
            logger.exception(
                "Error decrease_cart_item: %s",
                exc,
            )
            raise

        finally:
            if cursor is not None:
                cursor.close()

            conn.close()

    def remove_cart_item(
        self,
        avatar_uuid: str,
        product_code: str,
    ):
        """Remove one complete product line from an active cart."""

        conn = self._get_conn()
        cursor = None

        try:
            cursor = conn.cursor(dictionary=True)

            cursor.execute(
                """
                SELECT id
                FROM shopping_carts
                WHERE avatar_uuid = %s
                  AND status = 'ACTIVE'
                FOR UPDATE
                """,
                (avatar_uuid,),
            )
            cart = cursor.fetchone()

            if not cart:
                raise BusinessRuleError("No active cart found")

            cursor.execute(
                """
                SELECT id
                FROM cart_items
                WHERE cart_id = %s
                  AND product_code = %s
                FOR UPDATE
                """,
                (cart["id"], product_code),
            )
            existing = cursor.fetchone()

            if not existing:
                raise BusinessRuleError("Product is not in cart")

            cursor.execute(
                """
                DELETE FROM cart_items
                WHERE id = %s
                """,
                (existing["id"],),
            )

            conn.commit()

        except Exception as exc:
            conn.rollback()
            logger.exception(
                "Error remove_cart_item: %s",
                exc,
            )
            raise

        finally:
            if cursor is not None:
                cursor.close()

            conn.close()

    def clear_cart(self, avatar_uuid: str):
        """Delete all item lines from an avatar's active cart."""

        conn = self._get_conn()
        cursor = None

        try:
            cursor = conn.cursor(dictionary=True)

            cursor.execute(
                """
                SELECT id
                FROM shopping_carts
                WHERE avatar_uuid = %s
                  AND status = 'ACTIVE'
                FOR UPDATE
                """,
                (avatar_uuid,),
            )
            cart = cursor.fetchone()

            if cart:
                cursor.execute(
                    """
                    DELETE FROM cart_items
                    WHERE cart_id = %s
                    """,
                    (cart["id"],),
                )

            conn.commit()

        except Exception as exc:
            conn.rollback()
            logger.exception("Error clear_cart: %s", exc)
            raise

        finally:
            if cursor is not None:
                cursor.close()

            conn.close()

    def create_transaction(
        self,
        avatar_uuid: str,
    ) -> Transaction:
        """Create an open transaction and lock the cart for checkout."""

        conn = self._get_conn()
        cursor = None

        try:
            cursor = conn.cursor(dictionary=True)

            cursor.execute(
                """
                SELECT
                    id,
                    trolley_uuid
                FROM shopping_carts
                WHERE avatar_uuid = %s
                  AND status = 'ACTIVE'
                FOR UPDATE
                """,
                (avatar_uuid,),
            )
            cart = cursor.fetchone()

            if not cart:
                raise BusinessRuleError("No active cart found")

            cursor.execute(
                """
                SELECT
                    ci.product_code,
                    p.name,
                    p.inventory_object_name,
                    ci.quantity,
                    ci.price
                FROM cart_items ci
                JOIN products p
                  ON ci.product_code = p.product_code
                WHERE ci.cart_id = %s
                """,
                (cart["id"],),
            )
            items = cursor.fetchall()

            if not items:
                raise BusinessRuleError("Cart is empty")

            transaction_code = str(uuid.uuid4())

            total_quantity = sum(
                item["quantity"]
                for item in items
            )

            total_amount = sum(
                item["quantity"] * item["price"]
                for item in items
            )

            cursor.execute(
                """
                INSERT INTO transactions (
                    transaction_code,
                    cart_id,
                    avatar_uuid,
                    trolley_uuid,
                    status,
                    total_amount,
                    total_quantity
                )
                VALUES (
                    %s,
                    %s,
                    %s,
                    %s,
                    'OPEN',
                    %s,
                    %s
                )
                """,
                (
                    transaction_code,
                    cart["id"],
                    avatar_uuid,
                    cart["trolley_uuid"],
                    total_amount,
                    total_quantity,
                ),
            )

            transaction_id = cursor.lastrowid

            for item in items:
                cursor.execute(
                    """
                    INSERT INTO transaction_items (
                        transaction_id,
                        product_code,
                        quantity,
                        price
                    )
                    VALUES (%s, %s, %s, %s)
                    """,
                    (
                        transaction_id,
                        item["product_code"],
                        item["quantity"],
                        item["price"],
                    ),
                )

            cursor.execute(
                """
                UPDATE shopping_carts
                SET status = 'CHECKOUT_LOCKED'
                WHERE id = %s
                """,
                (cart["id"],),
            )

            cursor.execute(
                """
                UPDATE trolleys
                SET status = 'CHECKOUT'
                WHERE trolley_uuid = %s
                """,
                (cart["trolley_uuid"],),
            )

            conn.commit()

            transaction = Transaction(
                id=transaction_id,
                transaction_code=transaction_code,
                cart_id=cart["id"],
                avatar_uuid=avatar_uuid,
                trolley_uuid=cart["trolley_uuid"],
                status=TransactionStatus.OPEN,
                total_amount=total_amount,
                total_quantity=total_quantity,
            )

            for item in items:
                transaction.items.append(
                    TransactionItem(
                        product_code=item["product_code"],
                        name=item["name"],
                        quantity=item["quantity"],
                        price=item["price"],
                        inventory_object_name=(
                            item["inventory_object_name"]
                        ),
                    )
                )

            return transaction

        except Exception as exc:
            conn.rollback()
            logger.exception(
                "Error create_transaction: %s",
                exc,
            )
            raise

        finally:
            if cursor is not None:
                cursor.close()

            conn.close()

    def confirm_checkout(
        self,
        tx_code: str,
        avatar_uuid: str,
    ) -> Transaction:
        """Confirm only the transaction that belongs to the requesting avatar."""

        conn = self._get_conn()
        cursor = None

        try:
            cursor = conn.cursor(dictionary=True)

            cursor.execute(
                """
                SELECT
                    id,
                    cart_id,
                    avatar_uuid,
                    trolley_uuid,
                    status,
                    total_amount,
                    total_quantity
                FROM transactions
                WHERE transaction_code = %s
                  AND avatar_uuid = %s
                FOR UPDATE
                """,
                (tx_code, avatar_uuid),
            )
            transaction_row = cursor.fetchone()

            if not transaction_row:
                raise BusinessRuleError("Transaction not found")

            if transaction_row["status"] != "OPEN":
                raise BusinessRuleError(
                    "Transaction is not open"
                )

            cursor.execute(
                """
                UPDATE transactions
                SET status = 'PAID'
                WHERE id = %s
                """,
                (transaction_row["id"],),
            )

            cursor.execute(
                """
                UPDATE shopping_carts
                SET status = 'COMPLETED'
                WHERE id = %s
                """,
                (transaction_row["cart_id"],),
            )

            cursor.execute(
                """
                UPDATE trolleys
                SET status = 'RETURNING'
                WHERE trolley_uuid = %s
                """,
                (transaction_row["trolley_uuid"],),
            )

            cursor.execute(
                """
                SELECT
                    ti.product_code,
                    p.name,
                    p.inventory_object_name,
                    ti.quantity,
                    ti.price
                FROM transaction_items ti
                JOIN products p
                  ON ti.product_code = p.product_code
                WHERE ti.transaction_id = %s
                """,
                (transaction_row["id"],),
            )
            items = cursor.fetchall()

            conn.commit()

            transaction = Transaction(
                id=transaction_row["id"],
                transaction_code=tx_code,
                cart_id=transaction_row["cart_id"],
                avatar_uuid=transaction_row["avatar_uuid"],
                trolley_uuid=transaction_row["trolley_uuid"],
                status=TransactionStatus.PAID,
                total_amount=transaction_row["total_amount"],
                total_quantity=transaction_row[
                    "total_quantity"
                ],
            )

            for item in items:
                transaction.items.append(
                    TransactionItem(
                        product_code=item["product_code"],
                        name=item["name"],
                        quantity=item["quantity"],
                        price=item["price"],
                        inventory_object_name=(
                            item["inventory_object_name"]
                        ),
                    )
                )

            return transaction

        except Exception as exc:
            conn.rollback()
            logger.exception(
                "Error confirm_checkout: %s",
                exc,
            )
            raise

        finally:
            if cursor is not None:
                cursor.close()

            conn.close()

    def cancel_checkout(self, avatar_uuid: str):
        """Cancel one open transaction and reopen its cart for the same avatar."""

        conn = self._get_conn()
        cursor = None

        try:
            cursor = conn.cursor(dictionary=True)

            cursor.execute(
                """
                SELECT
                    id,
                    cart_id,
                    trolley_uuid
                FROM transactions
                WHERE avatar_uuid = %s
                  AND status = 'OPEN'
                FOR UPDATE
                """,
                (avatar_uuid,),
            )
            transaction_row = cursor.fetchone()

            if not transaction_row:
                raise BusinessRuleError(
                    "No open transaction"
                )

            cursor.execute(
                """
                UPDATE transactions
                SET status = 'CANCELLED'
                WHERE id = %s
                """,
                (transaction_row["id"],),
            )

            cursor.execute(
                """
                UPDATE shopping_carts
                SET status = 'ACTIVE'
                WHERE id = %s
                """,
                (transaction_row["cart_id"],),
            )

            cursor.execute(
                """
                UPDATE trolleys
                SET status = 'IN_USE'
                WHERE trolley_uuid = %s
                """,
                (transaction_row["trolley_uuid"],),
            )

            conn.commit()

        except Exception as exc:
            conn.rollback()
            logger.exception(
                "Error cancel_checkout: %s",
                exc,
            )
            raise

        finally:
            if cursor is not None:
                cursor.close()

            conn.close()

    def confirm_delivery(
        self,
        tx_code: str,
        status: str,
    ):
        """Finalize delivery and make the associated trolley available again."""

        conn = self._get_conn()
        cursor = None

        try:
            cursor = conn.cursor(dictionary=True)

            status = status.upper()
            if status not in ("SUCCESS", "FAILED"):
                raise BusinessRuleError("Delivery status must be SUCCESS or FAILED.")

            cursor.execute(
                """
                SELECT
                    id,
                    status,
                    trolley_uuid
                FROM transactions
                WHERE transaction_code = %s
                FOR UPDATE
                """,
                (tx_code,),
            )
            transaction_row = cursor.fetchone()

            if not transaction_row:
                raise BusinessRuleError("Transaction not found")

            if transaction_row["status"] != "PAID":
                raise BusinessRuleError("Transaction not paid")

            if status == "FAILED":
                new_status = "DELIVERY_FAILED"
            else:
                new_status = "DELIVERED"

            cursor.execute(
                """
                UPDATE transactions
                SET status = %s
                WHERE id = %s
                """,
                (
                    new_status,
                    transaction_row["id"],
                ),
            )

            cursor.execute(
                """
                UPDATE trolleys
                SET
                    status = 'AVAILABLE',
                    current_avatar_uuid = NULL
                WHERE trolley_uuid = %s
                """,
                (transaction_row["trolley_uuid"],),
            )

            conn.commit()

        except Exception as exc:
            conn.rollback()
            logger.exception(
                "Error confirm_delivery: %s",
                exc,
            )
            raise

        finally:
            if cursor is not None:
                cursor.close()

            conn.close()


db = Database()
