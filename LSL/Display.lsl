// Displays the product name and price above the prim.

// Convert the prim's product code into the name shown above the product.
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


// Return the display price for the product represented by this prim.
string getProductPrice(string product_code)
{
    if (
        product_code == "MILK001" ||
        product_code == "APPLE001" ||
        product_code == "BREAD001"
    )
    {
        return "$0";
    }

    return "";
}


// Refresh hover text after rez or inventory changes.
updateDisplay()
{
    string product_code = llStringTrim(
        llGetObjectName(),
        STRING_TRIM
    );

    string product_name = getProductName(product_code);
    string product_price = getProductPrice(product_code);

    if (product_name == "")
    {
        llSetText("", ZERO_VECTOR, 0.0);
        return;
    }

    llSetText(
        product_name +
        "\nPrice: " +
        product_price,
        <1.0, 1.0, 1.0>,
        1.0
    );
}


// Keep the product label synchronized with the prim name and inventory.
default
{
    // Render the initial product label.
    state_entry()
    {
        updateDisplay();
    }


    // Re-render after the object is rezzed into the region.
    on_rez(integer start_parameter)
    {
        updateDisplay();
    }


    // Refresh only when a relevant inventory change is detected.
    changed(integer change)
    {
        if (change & CHANGED_INVENTORY)
        {
            updateDisplay();
        }
    }
}
