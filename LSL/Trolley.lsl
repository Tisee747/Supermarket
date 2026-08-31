// Trolley client: owns the in-world cart session and mirrors backend state.
// Keep the endpoint and object key aligned with the deployed backend settings.
string API_BASE_URL = "";
string API_KEY = "";

integer TROLLEY_RESET_CHANNEL = -889900;

integer DIALOG_MAIN = 1;
integer DIALOG_DECREASE = 2;
integer DIALOG_REMOVE = 3;
integer DIALOG_VIEW = 4;

integer PRODUCTS_PER_PAGE = 8;

// Positions the avatar close to the trolley handle.
vector PUSH_POSITION = <0.0, 0.58, -0.08>;

rotation PUSH_ROTATION =
    llEuler2Rot(<0.0, 0.0, -90.0> * DEG_TO_RAD);

// Positions the camera slightly above and behind the avatar.
vector CAMERA_EYE_OFFSET = <0.0, 0.80, 2.10>;

// Focuses the camera downward through the trolley basket.
vector CAMERA_AT_OFFSET = <0.0, -1.10, 0.65>;

float MOVE_SPEED = 2.8;
float TURN_SPEED_DEGREES = 75.0;
float MOVEMENT_INTERVAL = 0.08;
float RETURN_INTERVAL = 1.0;
float MAX_FRAME_DELTA = 0.12;
float STORE_BOUNDARY_MARGIN = 2.5;

integer HTTP_TIMEOUT_SECONDS = 15;
integer RELEASE_RETRY_SECONDS = 3;
integer ABANDON_TIMEOUT_SECONDS = 180;

// Defines the supermarket boundary in clockwise order.
list STORE_BOUNDARY = [
    <130.0, 131.0, 21.0>,
    <149.0, 141.0, 21.0>,
    <139.0, 161.0, 21.0>,
    <122.0, 150.0, 21.0>
];

vector home_position;
rotation home_rotation;

key current_avatar = NULL_KEY;
key reserved_avatar = NULL_KEY;
key claim_avatar = NULL_KEY;
key return_avatar = NULL_KEY;

integer held_controls = 0;
integer granted_permissions = 0;
integer controls_active = FALSE;
integer permission_denied = FALSE;

integer reset_listen = 0;
integer dialog_channel = 0;
integer dialog_listen = 0;
integer dialog_mode = 0;

integer is_claimed = FALSE;
integer is_returning = FALSE;
integer is_moving = FALSE;
integer is_resuming = FALSE;
integer release_after_claim = FALSE;

integer claim_deadline = 0;
integer release_deadline = 0;
integer release_retry_due = 0;
integer abandon_deadline = 0;

float last_motion_time = 0.0;

key claim_request_id = NULL_KEY;
key release_request_id = NULL_KEY;
key cart_text_request_id = NULL_KEY;
key cart_items_request_id = NULL_KEY;
key clear_request_id = NULL_KEY;
key decrease_request_id = NULL_KEY;
key remove_request_id = NULL_KEY;

key cart_text_request_avatar = NULL_KEY;
key cart_items_request_avatar = NULL_KEY;
key clear_request_avatar = NULL_KEY;
key decrease_request_avatar = NULL_KEY;
key remove_request_avatar = NULL_KEY;

integer requested_cart_action = 0;
integer cart_page = 0;

list cart_item_codes = [];
list cart_item_names = [];
list cart_item_quantities = [];

list active_product_buttons = [];
list active_product_codes = [];
list active_product_names = [];

string decrease_product_name = "";
string remove_product_name = "";


// Validates the HTTP response and API success state.
integer responseSucceeded(integer status, string body)
{
    if (status < 200 || status >= 300)
    {
        return FALSE;
    }

    string success_value = llJsonGetValue(
        body,
        ["success"]
    );

    if (success_value == "false")
    {
        return FALSE;
    }

    if (
        llSubStringIndex(body, "\"success\":false") != -1 ||
        llSubStringIndex(body, "\"success\": false") != -1
    )
    {
        return FALSE;
    }

    return TRUE;
}


// Extracts a readable API response message.
string responseMessage(string body)
{
    string message = llJsonGetValue(
        body,
        ["message"]
    );

    if (
        message == JSON_INVALID ||
        message == JSON_NULL ||
        message == ""
    )
    {
        return body;
    }

    return message;
}


// Clears hover text and displays status on the root prim only.
setTrolleyText(string text, vector color)
{
    integer link_number;
    integer link_count = llGetNumberOfPrims();

    for (
        link_number = 1;
        link_number <= link_count;
        ++link_number
    )
    {
        llSetLinkPrimitiveParamsFast(
            link_number,
            [
                PRIM_TEXT,
                "",
                ZERO_VECTOR,
                0.0
            ]
        );
    }

    llSetLinkPrimitiveParamsFast(
        LINK_ROOT,
        [
            PRIM_TEXT,
            text,
            color,
            1.0
        ]
    );
}


// Checks whether a position is inside the supermarket polygon.
integer isInsideStore(vector position)
{
    integer inside = FALSE;
    integer point_count = llGetListLength(STORE_BOUNDARY);

    integer current_index;
    integer previous_index = point_count - 1;

    for (
        current_index = 0;
        current_index < point_count;
        ++current_index
    )
    {
        vector current_point = llList2Vector(
            STORE_BOUNDARY,
            current_index
        );

        vector previous_point = llList2Vector(
            STORE_BOUNDARY,
            previous_index
        );

        integer crosses_y =
            (current_point.y > position.y) !=
            (previous_point.y > position.y);

        if (crosses_y)
        {
            float edge_x =
                (
                    (previous_point.x - current_point.x) *
                    (position.y - current_point.y) /
                    (previous_point.y - current_point.y)
                ) +
                current_point.x;

            if (position.x < edge_x)
            {
                inside = !inside;
            }
        }

        previous_index = current_index;
    }

    return inside;
}


// Calculates the shortest horizontal distance to a boundary segment.
float distanceToSegment(
    vector point,
    vector segment_start,
    vector segment_end
)
{
    vector segment = segment_end - segment_start;
    vector offset = point - segment_start;

    float segment_length_squared =
        (segment.x * segment.x) +
        (segment.y * segment.y);

    if (segment_length_squared <= 0.0001)
    {
        return llVecDist(
            <point.x, point.y, 0.0>,
            <segment_start.x, segment_start.y, 0.0>
        );
    }

    float projection =
        (
            (offset.x * segment.x) +
            (offset.y * segment.y)
        ) /
        segment_length_squared;

    if (projection < 0.0)
    {
        projection = 0.0;
    }
    else if (projection > 1.0)
    {
        projection = 1.0;
    }

    vector nearest_point =
        segment_start +
        (segment * projection);

    return llVecDist(
        <point.x, point.y, 0.0>,
        <nearest_point.x, nearest_point.y, 0.0>
    );
}


// Checks whether a position is inside or near the supermarket boundary.
integer isInsideStoreWithMargin(vector position)
{
    if (isInsideStore(position))
    {
        return TRUE;
    }

    integer point_count = llGetListLength(STORE_BOUNDARY);
    integer index;

    for (
        index = 0;
        index < point_count;
        ++index
    )
    {
        integer next_index =
            (index + 1) % point_count;

        vector segment_start = llList2Vector(
            STORE_BOUNDARY,
            index
        );

        vector segment_end = llList2Vector(
            STORE_BOUNDARY,
            next_index
        );

        if (
            distanceToSegment(
                position,
                segment_start,
                segment_end
            ) <= STORE_BOUNDARY_MARGIN
        )
        {
            return TRUE;
        }
    }

    return FALSE;
}


// Closes the active trolley dialog listener.
closeDialog()
{
    if (dialog_listen != 0)
    {
        llListenRemove(dialog_listen);
        dialog_listen = 0;
    }

    dialog_mode = 0;
}


// Creates a private dialog listener for the active customer.
openDialogListener(integer mode)
{
    closeDialog();

    dialog_mode = mode;
    dialog_channel =
        -100000 -
        (integer)llFrand(900000.0);

    dialog_listen = llListen(
        dialog_channel,
        "",
        current_avatar,
        ""
    );
}


// Displays the trolley management menu.
showMainMenu()
{
    if (
        current_avatar == NULL_KEY ||
        !is_claimed ||
        is_returning
    )
    {
        return;
    }

    openDialogListener(DIALOG_MAIN);

    llDialog(
        current_avatar,
        "Shopping Trolley",
        [
            "View Cart",
            "Decrease",
            "Remove",
            "Clear Cart",
            "Release",
            "Close"
        ],
        dialog_channel
    );
}


// Creates a compact product button label.
string buildProductButton(
    string product_name,
    integer quantity
)
{
    string suffix =
        " x" + (string)quantity;

    integer available_length =
        24 - llStringLength(suffix);

    if (available_length < 1)
    {
        available_length = 1;
    }

    if (
        llStringLength(product_name) >
        available_length
    )
    {
        product_name = llGetSubString(
            product_name,
            0,
            available_length - 1
        );
    }

    return product_name + suffix;
}


// Loads cart items from the API response.
integer loadCartItems(string body)
{
    cart_item_codes = [];
    cart_item_names = [];
    cart_item_quantities = [];

    string items_json = llJsonGetValue(
        body,
        ["data", "items"]
    );

    if (
        items_json == JSON_INVALID ||
        items_json == JSON_NULL ||
        items_json == "" ||
        items_json == "[]"
    )
    {
        return 0;
    }

    list items = llJson2List(items_json);
    integer item_count = llGetListLength(items);
    integer index;

    for (
        index = 0;
        index < item_count;
        ++index
    )
    {
        string item_json = llList2String(
            items,
            index
        );

        string product_code = llJsonGetValue(
            item_json,
            ["product_code"]
        );

        string product_name = llJsonGetValue(
            item_json,
            ["name"]
        );

        integer quantity = (integer)llJsonGetValue(
            item_json,
            ["quantity"]
        );

        if (
            product_code != JSON_INVALID &&
            product_code != JSON_NULL &&
            product_code != "" &&
            product_name != JSON_INVALID &&
            product_name != JSON_NULL &&
            product_name != "" &&
            quantity > 0
        )
        {
            cart_item_codes += [
                product_code
            ];

            cart_item_names += [
                product_name
            ];

            cart_item_quantities += [
                quantity
            ];
        }
    }

    return llGetListLength(cart_item_codes);
}


// Displays only products currently present in the cart.
showProductMenu(integer action_mode)
{
    if (
        current_avatar == NULL_KEY ||
        is_returning
    )
    {
        return;
    }

    integer total_items =
        llGetListLength(cart_item_codes);

    if (total_items == 0)
    {
        llRegionSayTo(
            current_avatar,
            0,
            "Cart kosong."
        );

        return;
    }

    integer page_count =
        (
            total_items +
            PRODUCTS_PER_PAGE -
            1
        ) /
        PRODUCTS_PER_PAGE;

    if (cart_page < 0)
    {
        cart_page = 0;
    }

    if (cart_page >= page_count)
    {
        cart_page =
            page_count - 1;
    }

    integer start_index =
        cart_page *
        PRODUCTS_PER_PAGE;

    integer end_index =
        start_index +
        PRODUCTS_PER_PAGE -
        1;

    if (end_index >= total_items)
    {
        end_index =
            total_items - 1;
    }

    list buttons = [];

    active_product_buttons = [];
    active_product_codes = [];
    active_product_names = [];

    integer index;

    for (
        index = start_index;
        index <= end_index;
        ++index
    )
    {
        string product_name = llList2String(
            cart_item_names,
            index
        );

        string product_code = llList2String(
            cart_item_codes,
            index
        );

        integer quantity = llList2Integer(
            cart_item_quantities,
            index
        );

        string button_label =
            buildProductButton(
                product_name,
                quantity
            );

        buttons += [button_label];

        active_product_buttons += [
            button_label
        ];

        active_product_codes += [
            product_code
        ];

        active_product_names += [
            product_name
        ];
    }

    if (cart_page > 0)
    {
        buttons += ["Prev"];
    }

    if (cart_page < page_count - 1)
    {
        buttons += ["Next"];
    }

    buttons += [
        "Back",
        "Close"
    ];

    string title =
        "Select product to decrease";

    if (action_mode == DIALOG_REMOVE)
    {
        title =
            "Select product to remove";
    }

    title +=
        "\nPage " +
        (string)(cart_page + 1) +
        "/" +
        (string)page_count;

    openDialogListener(action_mode);

    llDialog(
        current_avatar,
        title,
        buttons,
        dialog_channel
    );
}


// Stops animations controlled by the trolley.
stopAvatarAnimations()
{
    if (
        current_avatar == NULL_KEY ||
        llGetPermissionsKey() != current_avatar ||
        !(
            llGetPermissions() &
            PERMISSION_TRIGGER_ANIMATION
        )
    )
    {
        return;
    }

    llStopAnimation("sit");
    llStopAnimation("sit_ground");
    llStopAnimation("walk");
    llStopAnimation("stand");
}


// Applies the idle animation.
setIdleAnimation()
{
    if (
        current_avatar == NULL_KEY ||
        !is_moving
    )
    {
        return;
    }

    if (
        llGetPermissionsKey() == current_avatar &&
        (
            llGetPermissions() &
            PERMISSION_TRIGGER_ANIMATION
        )
    )
    {
        llStopAnimation("walk");
        llStartAnimation("stand");
    }

    is_moving = FALSE;
}


// Applies the walking animation.
setWalkingAnimation()
{
    if (
        current_avatar == NULL_KEY ||
        is_moving
    )
    {
        return;
    }

    if (
        llGetPermissionsKey() == current_avatar &&
        (
            llGetPermissions() &
            PERMISSION_TRIGGER_ANIMATION
        )
    )
    {
        llStopAnimation("sit");
        llStopAnimation("sit_ground");
        llStopAnimation("stand");
        llStartAnimation("walk");
    }

    is_moving = TRUE;
}


// Activates standard WASD and arrow-key controls.
activateControls()
{
    if (
        current_avatar == NULL_KEY ||
        !is_claimed ||
        controls_active ||
        is_returning ||
        permission_denied
    )
    {
        return;
    }

    if (
        !(
            granted_permissions &
            PERMISSION_TAKE_CONTROLS
        ) ||
        llGetPermissionsKey() != current_avatar
    )
    {
        return;
    }

    llTakeControls(
        CONTROL_FWD |
        CONTROL_BACK |
        CONTROL_LEFT |
        CONTROL_RIGHT |
        CONTROL_ROT_LEFT |
        CONTROL_ROT_RIGHT,
        TRUE,
        FALSE
    );

    held_controls = 0;
    controls_active = TRUE;
    last_motion_time = llGetTime();

    llSetTimerEvent(
        MOVEMENT_INTERVAL
    );
}


// Finalizes control activation for the current rider.
finalizeRiderActivation()
{
    if (
        current_avatar == NULL_KEY ||
        !is_claimed ||
        is_returning
    )
    {
        return;
    }

    activateControls();

    if (!controls_active)
    {
        return;
    }

    setTrolleyText(
        "Trolley in use",
        <1.0, 1.0, 0.0>
    );

    if (is_resuming)
    {
        llRegionSayTo(
            current_avatar,
            0,
            "Trolley dilanjutkan. Cart sebelumnya masih tersimpan."
        );
    }
    else
    {
        llRegionSayTo(
            current_avatar,
            0,
            "Trolley siap digunakan. Gunakan WASD atau Arrow Keys."
        );
    }

    is_resuming = FALSE;
}


// Releases movement controls and clears input state.
releaseControls()
{
    if (
        controls_active ||
        (
            llGetPermissions() &
            PERMISSION_TAKE_CONTROLS
        )
    )
    {
        llReleaseControls();
    }

    held_controls = 0;
    controls_active = FALSE;
    last_motion_time = 0.0;

    llSetTimerEvent(0.0);

    setIdleAnimation();
}


// Revokes permissions from the previous rider session.
revokeRuntimePermissions()
{
    releaseControls();

    llRequestPermissions(
        NULL_KEY,
        0
    );

    granted_permissions = 0;
}


// Starts the unattended trolley countdown.
startAbandonCountdown(key avatar)
{
    reserved_avatar = avatar;

    abandon_deadline =
        llGetUnixTime() +
        ABANDON_TIMEOUT_SECONDS;

    llSetTimerEvent(
        RETURN_INTERVAL
    );

    updateAbandonCountdown(
        ABANDON_TIMEOUT_SECONDS
    );
}


// Cancels the unattended trolley countdown.
cancelAbandonCountdown()
{
    reserved_avatar = NULL_KEY;
    abandon_deadline = 0;
}


// Updates the unattended trolley countdown text.
updateAbandonCountdown(
    integer remaining_seconds
)
{
    if (remaining_seconds < 0)
    {
        remaining_seconds = 0;
    }

    integer minutes =
        remaining_seconds / 60;

    integer seconds =
        remaining_seconds % 60;

    string second_text =
        (string)seconds;

    if (seconds < 10)
    {
        second_text =
            "0" + second_text;
    }

    setTrolleyText(
        "Trolley reserved\nAuto reset: " +
        (string)minutes +
        "m " +
        second_text +
        "s",
        <1.0, 0.7, 0.0>
    );
}


// Sends the trolley claim request.
sendClaimRequest(key avatar)
{
    string payload =
        llList2Json(
            JSON_OBJECT,
            [
                "avatar_uuid",
                (string)avatar
            ]
        );

    claim_avatar = avatar;

    claim_request_id =
        llHTTPRequest(
            API_BASE_URL +
            "/api/trolleys/resume",
            [
                HTTP_METHOD,
                "POST",

                HTTP_MIMETYPE,
                "application/json",

                HTTP_CUSTOM_HEADER,
                "X-Object-API-Key",
                API_KEY,

                HTTP_CUSTOM_HEADER,
                "X-SecondLife-Object-Key",
                (string)llGetKey()
            ],
            payload
        );

    claim_deadline =
        llGetUnixTime() +
        HTTP_TIMEOUT_SECONDS;

    llSetTimerEvent(
        RETURN_INTERVAL
    );
}


// Sends the trolley release request.
issueReleaseRequest()
{
    release_request_id =
        llHTTPRequest(
            API_BASE_URL +
            "/api/trolleys/release",
            [
                HTTP_METHOD,
                "POST",

                HTTP_MIMETYPE,
                "application/json",

                HTTP_CUSTOM_HEADER,
                "X-Object-API-Key",
                API_KEY,

                HTTP_CUSTOM_HEADER,
                "X-SecondLife-Object-Key",
                (string)llGetKey()
            ],
            "{}"
        );

    release_deadline =
        llGetUnixTime() +
        HTTP_TIMEOUT_SECONDS;

    release_retry_due = 0;

    llSetTimerEvent(
        RETURN_INTERVAL
    );
}


// Schedules a safe retry for backend trolley release.
scheduleReleaseRetry()
{
    release_request_id = NULL_KEY;

    release_retry_due =
        llGetUnixTime() +
        RELEASE_RETRY_SECONDS;

    llSetTimerEvent(
        RETURN_INTERVAL
    );

    setTrolleyText(
        "Trolley resetting...\nBackend retry",
        <1.0, 0.5, 0.0>
    );
}


// Clears request references from the previous session.
clearSessionRequests()
{
    claim_request_id = NULL_KEY;
    release_request_id = NULL_KEY;
    cart_text_request_id = NULL_KEY;
    cart_items_request_id = NULL_KEY;
    clear_request_id = NULL_KEY;
    decrease_request_id = NULL_KEY;
    remove_request_id = NULL_KEY;

    cart_text_request_avatar = NULL_KEY;
    cart_items_request_avatar = NULL_KEY;
    clear_request_avatar = NULL_KEY;
    decrease_request_avatar = NULL_KEY;
    remove_request_avatar = NULL_KEY;
}


// Restores the trolley to a clean reusable state.
completeReturn()
{
    closeDialog();
    revokeRuntimePermissions();
    clearSessionRequests();

    current_avatar = NULL_KEY;
    reserved_avatar = NULL_KEY;
    claim_avatar = NULL_KEY;
    return_avatar = NULL_KEY;

    is_claimed = FALSE;
    is_returning = FALSE;
    is_moving = FALSE;
    is_resuming = FALSE;
    release_after_claim = FALSE;
    permission_denied = FALSE;

    claim_deadline = 0;
    release_deadline = 0;
    release_retry_due = 0;
    abandon_deadline = 0;

    held_controls = 0;
    last_motion_time = 0.0;

    requested_cart_action = 0;
    cart_page = 0;

    cart_item_codes = [];
    cart_item_names = [];
    cart_item_quantities = [];

    active_product_buttons = [];
    active_product_codes = [];
    active_product_names = [];

    decrease_product_name = "";
    remove_product_name = "";

    llSetRot(home_rotation);
    llSetRegionPos(home_position);
    llSetTimerEvent(0.0);

    setTrolleyText(
        "Shopping Trolley\nRight click -> Ride",
        <0.0, 1.0, 0.0>
    );
}


// Returns the trolley home and abandons the active cart.
beginBackendReturn(
    string customer_message
)
{
    if (is_returning)
    {
        return;
    }

    is_returning = TRUE;
    is_resuming = FALSE;

    return_avatar =
        current_avatar;

    if (return_avatar == NULL_KEY)
    {
        return_avatar =
            reserved_avatar;
    }

    closeDialog();
    stopAvatarAnimations();
    revokeRuntimePermissions();

    key seated_avatar =
        llAvatarOnSitTarget();

    if (seated_avatar != NULL_KEY)
    {
        llUnSit(seated_avatar);
    }

    current_avatar = NULL_KEY;
    reserved_avatar = NULL_KEY;

    abandon_deadline = 0;
    is_moving = FALSE;
    permission_denied = FALSE;

    llSetRot(home_rotation);
    llSetRegionPos(home_position);

    setTrolleyText(
        "Trolley resetting...",
        <1.0, 1.0, 0.0>
    );

    if (
        return_avatar != NULL_KEY &&
        customer_message != ""
    )
    {
        llRegionSayTo(
            return_avatar,
            0,
            customer_message
        );
    }

    if (
        claim_request_id != NULL_KEY &&
        !is_claimed
    )
    {
        release_after_claim = TRUE;

        llSetTimerEvent(
            RETURN_INTERVAL
        );

        return;
    }

    release_after_claim = FALSE;
    is_claimed = FALSE;

    issueReleaseRequest();
}


// Requests the formatted cart summary.
requestCartText()
{
    if (
        current_avatar == NULL_KEY ||
        cart_text_request_id != NULL_KEY
    )
    {
        return;
    }

    cart_text_request_avatar =
        current_avatar;

    cart_text_request_id =
        llHTTPRequest(
            API_BASE_URL +
            "/api/carts/" +
            (string)current_avatar +
            "/text",
            [
                HTTP_METHOD,
                "GET",

                HTTP_CUSTOM_HEADER,
                "X-Object-API-Key",
                API_KEY
            ],
            ""
        );
}


// Requests cart items for a dynamic product menu.
requestCartItems(integer action_mode)
{
    if (
        current_avatar == NULL_KEY ||
        cart_items_request_id != NULL_KEY
    )
    {
        return;
    }

    requested_cart_action =
        action_mode;

    cart_items_request_avatar =
        current_avatar;

    cart_page = 0;

    cart_items_request_id =
        llHTTPRequest(
            API_BASE_URL +
            "/api/carts/" +
            (string)current_avatar,
            [
                HTTP_METHOD,
                "GET",

                HTTP_CUSTOM_HEADER,
                "X-Object-API-Key",
                API_KEY
            ],
            ""
        );

    llRegionSayTo(
        current_avatar,
        0,
        "Loading cart items..."
    );
}


// Sends a cart clear request.
requestClearCart()
{
    if (
        current_avatar == NULL_KEY ||
        clear_request_id != NULL_KEY
    )
    {
        return;
    }

    string payload =
        "{" +
            "\"avatar_uuid\":\"" +
            (string)current_avatar +
            "\"" +
        "}";

    clear_request_avatar =
        current_avatar;

    clear_request_id =
        llHTTPRequest(
            API_BASE_URL +
            "/api/carts/clear",
            [
                HTTP_METHOD,
                "POST",

                HTTP_MIMETYPE,
                "application/json",

                HTTP_CUSTOM_HEADER,
                "X-Object-API-Key",
                API_KEY
            ],
            payload
        );
}


// Sends a cart item modification request.
sendItemRequest(
    string endpoint,
    string product_code,
    string product_name,
    integer action_mode
)
{
    if (
        current_avatar == NULL_KEY ||
        product_code == ""
    )
    {
        return;
    }

    if (
        action_mode == DIALOG_REMOVE &&
        remove_request_id != NULL_KEY
    )
    {
        llRegionSayTo(
            current_avatar,
            0,
            "Remove request masih diproses."
        );

        return;
    }

    if (
        action_mode == DIALOG_DECREASE &&
        decrease_request_id != NULL_KEY
    )
    {
        llRegionSayTo(
            current_avatar,
            0,
            "Decrease request masih diproses."
        );

        return;
    }

    string payload =
        "{" +
            "\"avatar_uuid\":\"" +
            (string)current_avatar +
            "\"," +
            "\"product_code\":\"" +
            product_code +
            "\"" +
        "}";

    key request_id =
        llHTTPRequest(
            API_BASE_URL +
            endpoint,
            [
                HTTP_METHOD,
                "POST",

                HTTP_MIMETYPE,
                "application/json",

                HTTP_CUSTOM_HEADER,
                "X-Object-API-Key",
                API_KEY
            ],
            payload
        );

    if (request_id == NULL_KEY)
    {
        llRegionSayTo(
            current_avatar,
            0,
            "Cart belum bisa diperbarui. Coba lagi."
        );

        return;
    }

    if (action_mode == DIALOG_REMOVE)
    {
        remove_request_id =
            request_id;

        remove_request_avatar =
            current_avatar;

        remove_product_name =
            product_name;
    }
    else
    {
        decrease_request_id =
            request_id;

        decrease_request_avatar =
            current_avatar;

        decrease_product_name =
            product_name;
    }
}


// Handle trolley lifecycle, movement controls, menus, and API callbacks.
default
{
    // Initialize the home transform and interaction listeners.
    state_entry()
    {
        home_position = llGetPos();
        home_rotation = llGetRot();

        llSetStatus(
            STATUS_PHYSICS,
            FALSE
        );

        llReleaseControls();

        llRequestPermissions(
            NULL_KEY,
            0
        );

        llSitTarget(
            PUSH_POSITION,
            PUSH_ROTATION
        );

        // Applies a smooth overhead trolley camera.
        llSetCameraEyeOffset(
            CAMERA_EYE_OFFSET
        );

        llSetCameraAtOffset(
            CAMERA_AT_OFFSET
        );

        llForceMouselook(FALSE);
        llSetSitText("Ride");

        reset_listen = llListen(
            TROLLEY_RESET_CHANNEL,
            "",
            NULL_KEY,
            ""
        );

        setTrolleyText(
            "Shopping Trolley\nRight click -> Ride",
            <0.0, 1.0, 0.0>
        );
    }


    // Reinitialize transient state after the trolley is rezzed.
    on_rez(integer start_parameter)
    {
        llResetScript();
    }


    // Stop control permissions when the rider or linkset state changes.
    changed(integer change)
    {
        if (!(change & CHANGED_LINK))
        {
            return;
        }

        key sitter =
            llAvatarOnSitTarget();

        if (is_returning)
        {
            if (sitter != NULL_KEY)
            {
                llUnSit(sitter);
            }

            return;
        }

        if (
            sitter != NULL_KEY &&
            current_avatar == NULL_KEY
        )
        {
            if (
                reserved_avatar != NULL_KEY &&
                sitter != reserved_avatar
            )
            {
                llRegionSayTo(
                    sitter,
                    0,
                    "Trolley masih reserved untuk pengguna sebelumnya."
                );

                llUnSit(sitter);
                return;
            }

            is_resuming =
                (
                    reserved_avatar != NULL_KEY &&
                    sitter == reserved_avatar &&
                    is_claimed
                );

            releaseControls();

            current_avatar = sitter;

            cancelAbandonCountdown();

            held_controls = 0;
            granted_permissions = 0;
            controls_active = FALSE;
            permission_denied = FALSE;
            is_moving = FALSE;

            if (is_resuming)
            {
                setTrolleyText(
                    "Trolley resuming...",
                    <1.0, 1.0, 0.0>
                );
            }
            else
            {
                setTrolleyText(
                    "Trolley connecting...",
                    <1.0, 1.0, 0.0>
                );
            }

            llRequestPermissions(
                current_avatar,
                PERMISSION_TAKE_CONTROLS |
                PERMISSION_TRIGGER_ANIMATION
            );

            return;
        }

        if (
            sitter == NULL_KEY &&
            current_avatar != NULL_KEY
        )
        {
            key previous_avatar =
                current_avatar;

            stopAvatarAnimations();
            revokeRuntimePermissions();
            closeDialog();

            current_avatar = NULL_KEY;
            permission_denied = FALSE;
            is_moving = FALSE;
            is_resuming = FALSE;

            startAbandonCountdown(
                previous_avatar
            );

            llRegionSayTo(
                previous_avatar,
                0,
                "Trolley reserved selama 3 menit. Ride kembali untuk melanjutkan cart."
            );
        }
    }


    run_time_permissions(integer permissions)
    {
        if (
            current_avatar == NULL_KEY ||
            is_returning ||
            llGetPermissionsKey() != current_avatar
        )
        {
            return;
        }

        granted_permissions =
            permissions;

        if (
            !(
                permissions &
                PERMISSION_TAKE_CONTROLS
            )
        )
        {
            permission_denied = TRUE;

            llRegionSayTo(
                current_avatar,
                0,
                "Control permission is required to use the trolley."
            );

            beginBackendReturn(
                "Trolley released."
            );

            return;
        }

        if (
            permissions &
            PERMISSION_TRIGGER_ANIMATION
        )
        {
            llStopAnimation("sit");
            llStopAnimation("sit_ground");
            llStartAnimation("stand");
        }

        if (
            !is_claimed &&
            claim_request_id == NULL_KEY
        )
        {
            sendClaimRequest(
                current_avatar
            );

            return;
        }

        if (!is_claimed)
        {
            return;
        }

        finalizeRiderActivation();
    }


    control(
        key avatar_id,
        integer level,
        integer edge
    )
    {
        if (
            avatar_id != current_avatar ||
            !controls_active ||
            is_returning
        )
        {
            return;
        }

        held_controls = level;
    }


    // Drive return retries, abandonment timeout, and movement animation.
    timer()
    {
        integer now =
            llGetUnixTime();

        if (is_returning)
        {
            if (
                release_after_claim &&
                claim_request_id != NULL_KEY
            )
            {
                if (now >= claim_deadline)
                {
                    claim_request_id =
                        NULL_KEY;

                    release_after_claim =
                        FALSE;

                    is_claimed = FALSE;

                    issueReleaseRequest();
                }

                return;
            }

            if (
                release_request_id != NULL_KEY
            )
            {
                if (now >= release_deadline)
                {
                    scheduleReleaseRetry();
                }

                return;
            }

            if (
                release_retry_due != 0 &&
                now >= release_retry_due
            )
            {
                issueReleaseRequest();
            }

            return;
        }

        if (
            claim_request_id != NULL_KEY &&
            !is_claimed &&
            now >= claim_deadline
        )
        {
            claim_request_id = NULL_KEY;

            beginBackendReturn(
                "Trolley connection timed out. Cart was abandoned."
            );

            return;
        }

        if (
            reserved_avatar != NULL_KEY &&
            current_avatar == NULL_KEY &&
            abandon_deadline != 0
        )
        {
            integer remaining_seconds =
                abandon_deadline - now;

            if (remaining_seconds <= 0)
            {
                beginBackendReturn(
                    "Trolley ditinggalkan terlalu lama. Cart dikosongkan dan trolley direset."
                );

                return;
            }

            updateAbandonCountdown(
                remaining_seconds
            );

            return;
        }

        if (
            current_avatar == NULL_KEY ||
            !is_claimed ||
            !controls_active
        )
        {
            return;
        }

        float current_motion_time =
            llGetTime();

        float frame_delta =
            current_motion_time -
            last_motion_time;

        last_motion_time =
            current_motion_time;

        if (frame_delta <= 0.0)
        {
            frame_delta =
                MOVEMENT_INTERVAL;
        }
        else if (frame_delta > MAX_FRAME_DELTA)
        {
            frame_delta =
                MAX_FRAME_DELTA;
        }

        vector current_position =
            llGetPos();

        rotation current_rotation =
            llGetRot();

        vector new_position =
            current_position;

        rotation new_rotation =
            current_rotation;

        float turn_step =
            TURN_SPEED_DEGREES *
            frame_delta;

        float move_step =
            MOVE_SPEED *
            frame_delta;

        integer movement_detected =
            FALSE;

        if (
            (
                held_controls &
                CONTROL_LEFT
            ) ||
            (
                held_controls &
                CONTROL_ROT_LEFT
            )
        )
        {
            new_rotation =
                llEuler2Rot(
                    <0.0, 0.0, turn_step> *
                    DEG_TO_RAD
                ) *
                new_rotation;

            movement_detected = TRUE;
        }

        if (
            (
                held_controls &
                CONTROL_RIGHT
            ) ||
            (
                held_controls &
                CONTROL_ROT_RIGHT
            )
        )
        {
            new_rotation =
                llEuler2Rot(
                    <0.0, 0.0, -turn_step> *
                    DEG_TO_RAD
                ) *
                new_rotation;

            movement_detected = TRUE;
        }

        if (
            held_controls &
            CONTROL_FWD
        )
        {
            new_position -=
                llRot2Left(new_rotation) *
                move_step;

            movement_detected = TRUE;
        }

        if (
            held_controls &
            CONTROL_BACK
        )
        {
            new_position +=
                llRot2Left(new_rotation) *
                move_step;

            movement_detected = TRUE;
        }

        if (!movement_detected)
        {
            setIdleAnimation();
            return;
        }

        if (
            !isInsideStoreWithMargin(
                new_position
            )
        )
        {
            beginBackendReturn(
                "Trolley keluar area supermarket. Cart dikosongkan dan trolley dikembalikan."
            );

            return;
        }

        setWalkingAnimation();

        if (
            new_rotation !=
            current_rotation
        )
        {
            llSetRot(
                new_rotation
            );
        }

        if (
            new_position !=
            current_position
        )
        {
            llSetRegionPos(
                new_position
            );
        }
    }


    // Open the menu or explain the current trolley ownership state.
    touch_start(integer total_number)
    {
        key toucher =
            llDetectedKey(0);

        if (is_returning)
        {
            llRegionSayTo(
                toucher,
                0,
                "Trolley sedang melakukan reset backend."
            );

            return;
        }

        if (current_avatar == NULL_KEY)
        {
            if (reserved_avatar != NULL_KEY)
            {
                if (toucher == reserved_avatar)
                {
                    llRegionSayTo(
                        toucher,
                        0,
                        "Right click lalu pilih Ride untuk melanjutkan cart."
                    );
                }
                else
                {
                    llRegionSayTo(
                        toucher,
                        0,
                        "Trolley masih reserved untuk pengguna sebelumnya."
                    );
                }

                return;
            }

            llRegionSayTo(
                toucher,
                0,
                "Right click trolley lalu pilih Ride."
            );

            return;
        }

        if (toucher != current_avatar)
        {
            llRegionSayTo(
                toucher,
                0,
                "Trolley sedang digunakan pelanggan lain."
            );

            return;
        }

        showMainMenu();
    }


    // Handle reset broadcasts and customer menu selections.
    listen(
        integer channel,
        string name,
        key id,
        string message
    )
    {
        if (channel == TROLLEY_RESET_CHANNEL)
        {
            list parts =
                llParseStringKeepNulls(
                    message,
                    ["|"],
                    []
                );

            if (llGetListLength(parts) < 2)
            {
                return;
            }

            string command =
                llList2String(parts, 0);

            string target_trolley =
                llList2String(parts, 1);

            if (
                command == "RESET" &&
                target_trolley ==
                    (string)llGetKey()
            )
            {
                if (is_returning)
                {
                    return;
                }

                beginBackendReturn(
                    "Checkout selesai. Trolley dikembalikan."
                );
            }

            return;
        }

        if (
            channel != dialog_channel ||
            id != current_avatar
        )
        {
            return;
        }

        integer selected_mode =
            dialog_mode;

        closeDialog();

        if (message == "Close")
        {
            return;
        }

        if (message == "Back")
        {
            showMainMenu();
            return;
        }

        if (selected_mode == DIALOG_MAIN)
        {
            if (message == "View Cart")
            {
                requestCartText();
                return;
            }

            if (message == "Decrease")
            {
                requestCartItems(
                    DIALOG_DECREASE
                );

                return;
            }

            if (message == "Remove")
            {
                requestCartItems(
                    DIALOG_REMOVE
                );

                return;
            }

            if (message == "Clear Cart")
            {
                requestClearCart();
                return;
            }

            if (message == "Release")
            {
                beginBackendReturn(
                    "Trolley dilepas. Cart dikosongkan."
                );

                return;
            }
        }

        if (
            selected_mode == DIALOG_DECREASE ||
            selected_mode == DIALOG_REMOVE
        )
        {
            if (message == "Prev")
            {
                cart_page -= 1;

                showProductMenu(
                    selected_mode
                );

                return;
            }

            if (message == "Next")
            {
                cart_page += 1;

                showProductMenu(
                    selected_mode
                );

                return;
            }

            integer button_index =
                llListFindList(
                    active_product_buttons,
                    [message]
                );

            if (button_index == -1)
            {
                llRegionSayTo(
                    current_avatar,
                    0,
                    "Product selection is no longer valid."
                );

                return;
            }

            string product_code =
                llList2String(
                    active_product_codes,
                    button_index
                );

            string product_name =
                llList2String(
                    active_product_names,
                    button_index
                );

            if (
                selected_mode ==
                DIALOG_DECREASE
            )
            {
                sendItemRequest(
                    "/api/carts/items/decrease",
                    product_code,
                    product_name,
                    DIALOG_DECREASE
                );
            }
            else
            {
                sendItemRequest(
                    "/api/carts/items/remove",
                    product_code,
                    product_name,
                    DIALOG_REMOVE
                );
            }
        }
    }


    // Route asynchronous responses to the correct trolley workflow.
    http_response(
        key received_request_id,
        integer status,
        list metadata,
        string body
    )
    {
        if (
            received_request_id ==
            claim_request_id
        )
        {
            claim_request_id =
                NULL_KEY;

            if (
                !responseSucceeded(
                    status,
                    body
                )
            )
            {
                if (
                    is_returning ||
                    release_after_claim
                )
                {
                    release_after_claim =
                        FALSE;

                    completeReturn();
                    return;
                }

                key failed_avatar =
                    current_avatar;

                if (failed_avatar == NULL_KEY)
                {
                    failed_avatar =
                        reserved_avatar;
                }

                string error_message =
                    responseMessage(body);

                stopAvatarAnimations();
                revokeRuntimePermissions();
                closeDialog();

                current_avatar = NULL_KEY;
                reserved_avatar = NULL_KEY;
                claim_avatar = NULL_KEY;

                abandon_deadline = 0;
                permission_denied = FALSE;
                is_claimed = FALSE;
                is_moving = FALSE;
                is_resuming = FALSE;

                if (failed_avatar != NULL_KEY)
                {
                    llRegionSayTo(
                        failed_avatar,
                        0,
                        error_message
                    );

                    llUnSit(
                        failed_avatar
                    );
                }

                setTrolleyText(
                    "Shopping Trolley\nRight click -> Ride",
                    <0.0, 1.0, 0.0>
                );

                return;
            }

            is_claimed = TRUE;

            if (
                is_returning ||
                release_after_claim
            )
            {
                release_after_claim =
                    FALSE;

                is_claimed = FALSE;

                issueReleaseRequest();
                return;
            }

            if (
                current_avatar == NULL_KEY &&
                reserved_avatar == claim_avatar
            )
            {
                llSetTimerEvent(
                    RETURN_INTERVAL
                );

                return;
            }

            if (
                current_avatar == NULL_KEY ||
                current_avatar != claim_avatar
            )
            {
                beginBackendReturn(
                    "Trolley claim was abandoned."
                );

                return;
            }

            if (permission_denied)
            {
                beginBackendReturn(
                    "Trolley released."
                );

                return;
            }

            finalizeRiderActivation();

            if (!controls_active)
            {
                setTrolleyText(
                    "Waiting for control permission...",
                    <1.0, 1.0, 0.0>
                );
            }

            return;
        }

        if (
            received_request_id ==
            release_request_id
        )
        {
            release_request_id =
                NULL_KEY;

            if (
                !responseSucceeded(
                    status,
                    body
                )
            )
            {
                scheduleReleaseRetry();
                return;
            }

            completeReturn();
            return;
        }

        if (
            received_request_id ==
            cart_text_request_id
        )
        {
            key response_avatar =
                cart_text_request_avatar;

            cart_text_request_id =
                NULL_KEY;

            cart_text_request_avatar =
                NULL_KEY;

            if (response_avatar == NULL_KEY)
            {
                return;
            }

            if (
                !responseSucceeded(
                    status,
                    body
                )
            )
            {
                llRegionSayTo(
                    response_avatar,
                    0,
                    responseMessage(body)
                );

                return;
            }

            if (
                current_avatar != response_avatar ||
                is_returning
            )
            {
                return;
            }

            openDialogListener(
                DIALOG_VIEW
            );

            llDialog(
                current_avatar,
                responseMessage(body),
                [
                    "Back",
                    "Close"
                ],
                dialog_channel
            );

            return;
        }

        if (
            received_request_id ==
            cart_items_request_id
        )
        {
            key response_avatar =
                cart_items_request_avatar;

            integer action_mode =
                requested_cart_action;

            cart_items_request_id =
                NULL_KEY;

            cart_items_request_avatar =
                NULL_KEY;

            requested_cart_action = 0;

            if (response_avatar == NULL_KEY)
            {
                return;
            }

            if (
                !responseSucceeded(
                    status,
                    body
                )
            )
            {
                llRegionSayTo(
                    response_avatar,
                    0,
                    responseMessage(body)
                );

                return;
            }

            integer item_count =
                loadCartItems(body);

            if (item_count == 0)
            {
                llRegionSayTo(
                    response_avatar,
                    0,
                    "Cart kosong."
                );

                return;
            }

            if (
                current_avatar != response_avatar ||
                is_returning
            )
            {
                return;
            }

            showProductMenu(
                action_mode
            );

            return;
        }

        if (
            received_request_id ==
            clear_request_id
        )
        {
            key response_avatar =
                clear_request_avatar;

            clear_request_id =
                NULL_KEY;

            clear_request_avatar =
                NULL_KEY;

            if (response_avatar == NULL_KEY)
            {
                return;
            }

            if (
                !responseSucceeded(
                    status,
                    body
                )
            )
            {
                llRegionSayTo(
                    response_avatar,
                    0,
                    responseMessage(body)
                );

                return;
            }

            cart_item_codes = [];
            cart_item_names = [];
            cart_item_quantities = [];

            llRegionSayTo(
                response_avatar,
                0,
                "Isi trolley berhasil dikosongkan."
            );

            return;
        }

        if (
            received_request_id ==
            decrease_request_id
        )
        {
            key response_avatar =
                decrease_request_avatar;

            string product_name =
                decrease_product_name;

            decrease_request_id =
                NULL_KEY;

            decrease_request_avatar =
                NULL_KEY;

            decrease_product_name = "";

            if (response_avatar == NULL_KEY)
            {
                return;
            }

            if (
                !responseSucceeded(
                    status,
                    body
                )
            )
            {
                llRegionSayTo(
                    response_avatar,
                    0,
                    responseMessage(body)
                );

                return;
            }

            cart_item_codes = [];
            cart_item_names = [];
            cart_item_quantities = [];

            llRegionSayTo(
                response_avatar,
                0,
                "Jumlah " +
                product_name +
                " berhasil dikurangi."
            );

            return;
        }

        if (
            received_request_id ==
            remove_request_id
        )
        {
            key response_avatar =
                remove_request_avatar;

            string product_name =
                remove_product_name;

            remove_request_id =
                NULL_KEY;

            remove_request_avatar =
                NULL_KEY;

            remove_product_name = "";

            if (response_avatar == NULL_KEY)
            {
                return;
            }

            if (
                !responseSucceeded(
                    status,
                    body
                )
            )
            {
                llRegionSayTo(
                    response_avatar,
                    0,
                    responseMessage(body)
                );

                return;
            }

            cart_item_codes = [];
            cart_item_names = [];
            cart_item_quantities = [];

            llRegionSayTo(
                response_avatar,
                0,
                product_name +
                " berhasil dihapus dari trolley."
            );
        }
    }
}
