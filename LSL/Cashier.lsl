// Cashier client: previews checkout, confirms payment, and reports delivery.
// Keep the endpoint and object key aligned with the deployed backend settings.
string API_BASE_URL = "";
string API_KEY = "";
integer TROLLEY_RESET_CHANNEL = -889900;

key current_customer = NULL_KEY;
key preview_request_id = NULL_KEY;
key confirm_request_id = NULL_KEY;
key delivery_request_id = NULL_KEY;
key cancel_request_id = NULL_KEY;

integer dialog_channel = 0;
integer dialog_listen = 0;
string transaction_code = "";
string trolley_uuid = "";

// Accept only successful HTTP responses whose API envelope is successful.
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

    if (llSubStringIndex(body, "\"success\":false") != -1 ||
        llSubStringIndex(body, "\"success\": false") != -1)
    {
        return FALSE;
    }

    return TRUE;
}

// Extract the short message that can be shown to the customer in-world.
string responseMessage(string body)
{
    string message = llJsonGetValue(body, ["message"]);
    if (message == JSON_INVALID || message == "")
    {
        return body;
    }
    return message;
}

// Remove the temporary payment dialog listener when the flow ends.
closeDialog()
{
    if (dialog_listen != 0)
    {
        llListenRemove(dialog_listen);
        dialog_listen = 0;
    }
}

// Clear all state so the cashier can safely serve the next customer.
clearSession()
{
    closeDialog();
    current_customer = NULL_KEY;
    transaction_code = "";
    trolley_uuid = "";
    preview_request_id = NULL_KEY;
    confirm_request_id = NULL_KEY;
    delivery_request_id = NULL_KEY;
    cancel_request_id = NULL_KEY;
    llSetTimerEvent(0.0);
}

// Cancel an open checkout when the customer declines or times out.
sendCancel()
{
    if (current_customer == NULL_KEY)
    {
        clearSession();
        return;
    }

    string payload =
        "{\"avatar_uuid\":\"" + (string)current_customer + "\"}";

    cancel_request_id = llHTTPRequest(
        API_BASE_URL + "/api/checkout/cancel",
        [
            HTTP_METHOD, "POST",
            HTTP_MIMETYPE, "application/json",
            HTTP_CUSTOM_HEADER, "X-Object-API-Key", API_KEY
        ],
        payload
    );
}

// Handle cashier initialization, API responses, dialog actions, and timeout.
default
{
    // Show the cashier's available interaction when the object starts.
    state_entry()
    {
        llSetText("Cashier\nTouch to checkout", <0.0, 1.0, 0.0>, 1.0);
    }

    // Start one checkout preview and reserve the cashier for that customer.
    touch_start(integer total_number)
    {
        key customer = llDetectedKey(0);

        if (current_customer != NULL_KEY)
        {
            llRegionSayTo(customer, 0, "Kasir sedang memproses checkout. Tunggu sebentar.");
            return;
        }

        current_customer = customer;

        string payload =
            "{\"avatar_uuid\":\"" + (string)current_customer + "\"}";

        preview_request_id = llHTTPRequest(
            API_BASE_URL + "/api/checkout/preview",
            [
                HTTP_METHOD, "POST",
                HTTP_MIMETYPE, "application/json",
                HTTP_CUSTOM_HEADER, "X-Object-API-Key", API_KEY
            ],
            payload
        );
    }

    // Route each asynchronous response to the matching checkout stage.
    http_response(key request_id, integer status, list metadata, string body)
    {
        if (request_id == preview_request_id)
        {
            if (responseSucceeded(status, body) == FALSE)
            {
                llRegionSayTo(
                    current_customer,
                    0,
                    "Checkout gagal: " + responseMessage(body)
                );
                clearSession();
                return;
            }

            transaction_code = llJsonGetValue(
                body,
                ["data", "transaction_code"]
            );

            string receipt = responseMessage(body);
            dialog_channel = -100000 - (integer)llFrand(900000.0);
            dialog_listen = llListen(dialog_channel, "", current_customer, "");

            llDialog(
                current_customer,
                "Rincian belanja:\n\n" + receipt + "\n\nLanjut bayar?",
                ["Pay", "Cancel"],
                dialog_channel
            );
            llSetTimerEvent(60.0);
            return;
        }

        if (request_id == confirm_request_id)
        {
            if (responseSucceeded(status, body) == FALSE)
            {
                llRegionSayTo(
                    current_customer,
                    0,
                    "Pembayaran gagal: " + responseMessage(body)
                );
                clearSession();
                return;
            }

            trolley_uuid = llJsonGetValue(body, ["data", "trolley_uuid"]);

            integer index = 0;
            integer finished = FALSE;
            integer delivered_count = 0;
            string delivery_status = "SUCCESS";
            list failed_items = [];

            while (index < 100 && finished == FALSE)
            {
                string inventory_name = llJsonGetValue(
                    body,
                    ["data", "items", index, "inventory_object_name"]
                );

                if (inventory_name == JSON_INVALID || inventory_name == "")
                {
                    finished = TRUE;
                }
                else
                {
                    integer quantity = (integer)llJsonGetValue(
                        body,
                        ["data", "items", index, "quantity"]
                    );

                    if (quantity < 1)
                    {
                        quantity = 1;
                    }

                    if (llGetInventoryType(inventory_name) == INVENTORY_OBJECT)
                    {
                        integer copy_index = 0;
                        while (copy_index < quantity)
                        {
                            llGiveInventory(current_customer, inventory_name);
                            delivered_count += 1;
                            copy_index += 1;
                        }
                    }
                    else
                    {
                        delivery_status = "FAILED";
                        failed_items += [inventory_name];
                        llRegionSayTo(
                            current_customer,
                            0,
                            "Barang kasir tidak ditemukan: " + inventory_name
                        );
                    }

                    index += 1;
                }
            }

            string failed_json = llList2Json(JSON_ARRAY, failed_items);
            string delivery_payload =
                "{\"transaction_code\":\"" + transaction_code +
                "\",\"status\":\"" + delivery_status +
                "\",\"failed_items\":" + failed_json + "}";

            delivery_request_id = llHTTPRequest(
                API_BASE_URL + "/api/delivery/confirm",
                [
                    HTTP_METHOD, "POST",
                    HTTP_MIMETYPE, "application/json",
                    HTTP_CUSTOM_HEADER, "X-Object-API-Key", API_KEY
                ],
                delivery_payload
            );

            llRegionSayTo(
                current_customer,
                0,
                "Pembayaran berhasil. " + (string)delivered_count + " barang dikirim ke inventory."
            );
            return;
        }

        if (request_id == delivery_request_id)
        {
            if (responseSucceeded(status, body))
            {
                llRegionSay(
                    TROLLEY_RESET_CHANNEL,
                    "RESET|" + trolley_uuid + "|" +
                    (string)current_customer + "|" + transaction_code
                );
                llRegionSayTo(
                    current_customer,
                    0,
                    "Checkout selesai. Troli kembali ke tempat awal."
                );
            }
            else
            {
                llRegionSayTo(
                    current_customer,
                    0,
                    "Barang sudah diproses, tetapi konfirmasi delivery gagal: " +
                    responseMessage(body)
                );
            }

            clearSession();
            return;
        }

        if (request_id == cancel_request_id)
        {
            llRegionSayTo(current_customer, 0, "Checkout dibatalkan.");
            clearSession();
        }
    }

    // Process the customer's payment or cancellation dialog selection.
    listen(integer channel, string name, key id, string message)
    {
        if (channel != dialog_channel || id != current_customer)
        {
            return;
        }

        closeDialog();
        llSetTimerEvent(0.0);

        if (message == "Pay")
        {
            string payload =
                "{\"avatar_uuid\":\"" + (string)current_customer +
                "\",\"transaction_code\":\"" + transaction_code + "\"}";

            confirm_request_id = llHTTPRequest(
                API_BASE_URL + "/api/checkout/free-confirm",
                [
                    HTTP_METHOD, "POST",
                    HTTP_MIMETYPE, "application/json",
                    HTTP_CUSTOM_HEADER, "X-Object-API-Key", API_KEY
                ],
                payload
            );
        }
        else
        {
            sendCancel();
        }
    }

    // Treat an unanswered payment dialog as a cancelled checkout.
    timer()
    {
        closeDialog();
        sendCancel();
    }
}
