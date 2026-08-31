// Product shelf client: adds a touched product to the active trolley cart.
// Keep the endpoint and object key aligned with the deployed backend settings.
string API_BASE_URL = "";
string API_KEY = "";

integer VISUAL_INIT_CHANNEL = -889901;

key request_id = NULL_KEY;
key current_customer = NULL_KEY;

string current_product_code = "";
string current_product_name = "";
string current_visual_object = "";

string pending_trolley_uuid = "";
integer pending_nonce = 0;


// Maps product codes to display names.
string getProductName(string product_code)
{
    if (product_code == "MILK001")
    {
        return "Milk";
    }

    if (product_code == "APPLE001")
    {
        return "Apple";
    }

    if (product_code == "BREAD001")
    {
        return "Bread";
    }

    return "";
}


// Maps product codes to visual inventory objects.
string getVisualObject(string product_code)
{
    if (product_code == "MILK001")
    {
        return "VISUAL_MILK";
    }

    if (product_code == "APPLE001")
    {
        return "VISUAL_APPLE";
    }

    if (product_code == "BREAD001")
    {
        return "VISUAL_BREAD";
    }

    return "";
}


// Validates HTTP status and API success state.
integer responseSucceeded(integer status, string body)
{
    if (status < 200 || status >= 300)
    {
        return FALSE;
    }

    string success_value = llJsonGetValue(body, ["success"]);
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


// Extracts the API response message.
string responseMessage(string body)
{
    string message = llJsonGetValue(body, ["message"]);

    if (
        message == JSON_INVALID ||
        message == ""
    )
    {
        return body;
    }

    return message;
}


// Extracts the trolley UUID from the API response.
string getTrolleyUuid(string body)
{
    string trolley_uuid = llJsonGetValue(
        body,
        ["data", "trolley_uuid"]
    );

    if (
        trolley_uuid == JSON_INVALID ||
        trolley_uuid == ""
    )
    {
        trolley_uuid = llJsonGetValue(
            body,
            ["trolley_uuid"]
        );
    }

    if (trolley_uuid == JSON_INVALID)
    {
        return "";
    }

    return trolley_uuid;
}


// Clears temporary request state.
resetRequestData()
{
    request_id = NULL_KEY;
    current_customer = NULL_KEY;

    current_product_code = "";
    current_product_name = "";
    current_visual_object = "";
}


default
{
    // Display the shelf's default interaction prompt.
    state_entry()
    {
        llSetText(
            "Touch a product",
            <0.0, 1.0, 0.0>,
            1.0
        );
    }


    // Submit one product addition and prepare its optional visual effect.
    touch_start(integer total_number)
    {
        key avatar_uuid = llDetectedKey(0);

        if (request_id != NULL_KEY)
        {
            llRegionSayTo(
                avatar_uuid,
                0,
                "Produk lain sedang diproses. Coba lagi sebentar."
            );

            return;
        }

        integer touched_link = llDetectedLinkNumber(0);

        string touched_name = llStringTrim(
            llGetLinkName(touched_link),
            STRING_TRIM
        );

        string product_name = getProductName(touched_name);
        string visual_object = getVisualObject(touched_name);

        if (product_name == "")
        {
            return;
        }

        current_customer = avatar_uuid;
        current_product_code = touched_name;
        current_product_name = product_name;
        current_visual_object = visual_object;

        string payload =
            "{" +
                "\"avatar_uuid\":\"" +
                (string)current_customer +
                "\"," +
                "\"product_code\":\"" +
                current_product_code +
                "\"," +
                "\"qty\":1" +
            "}";

        request_id = llHTTPRequest(
            API_BASE_URL + "/api/carts/items/add",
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
                current_customer,
                0,
                "Produk belum bisa ditambahkan. Coba lagi."
            );

            resetRequestData();
        }
    }


    // Handle the add result and rez the matching visual inventory object.
    http_response(
        key received_request_id,
        integer status,
        list metadata,
        string body
    )
    {
        if (received_request_id != request_id)
        {
            return;
        }

        request_id = NULL_KEY;

        if (!responseSucceeded(status, body))
        {
            string message = responseMessage(body);

            if (
                llSubStringIndex(
                    llToLower(message),
                    "no active cart found"
                ) != -1
            )
            {
                llRegionSayTo(
                    current_customer,
                    0,
                    "Silakan ambil trolley terlebih dahulu."
                );
            }
            else
            {
                llRegionSayTo(
                    current_customer,
                    0,
                    "Produk belum bisa ditambahkan. Coba lagi."
                );
            }

            resetRequestData();
            return;
        }

        llRegionSayTo(
            current_customer,
            0,
            current_product_name +
            " berhasil masuk ke trolley."
        );

        pending_trolley_uuid = getTrolleyUuid(body);

        if (pending_trolley_uuid == "")
        {
            resetRequestData();
            return;
        }

        if (
            current_visual_object == "" ||
            current_visual_object == "NONE"
        )
        {
            resetRequestData();
            return;
        }

        if (
            llGetInventoryType(current_visual_object) !=
            INVENTORY_OBJECT
        )
        {
            resetRequestData();
            return;
        }

        pending_nonce =
            1 + (integer)llFrand(2000000000.0);

        llRezObject(
            current_visual_object,
            llGetPos() + <0.0, 0.0, 1.0>,
            ZERO_VECTOR,
            ZERO_ROTATION,
            pending_nonce
        );

        resetRequestData();
    }


    // Bind a newly rezzed visual to the trolley that received the product.
    object_rez(key object_id)
    {
        if (
            pending_trolley_uuid == "" ||
            pending_nonce == 0
        )
        {
            return;
        }

        llSleep(0.2);

        llRegionSayTo(
            object_id,
            VISUAL_INIT_CHANNEL,
            "INIT|" +
            (string)pending_nonce +
            "|" +
            pending_trolley_uuid
        );

        pending_trolley_uuid = "";
        pending_nonce = 0;
    }
}
