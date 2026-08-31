// Temporary product visual that follows the active trolley basket.
integer VISUAL_INIT_CHANNEL = -889901;
vector BASKET_OFFSET = <0.0, 0.0, 0.8>;

integer init_nonce = 0;
integer init_listen = 0;
key target_trolley = NULL_KEY;
integer life_ticks = 0;

// Receive initialization, follow the trolley briefly, then self-delete.
default
{
    // Disable physics before the visual is positioned by script.
    state_entry()
    {
        llSetStatus(STATUS_PHYSICS, FALSE);
    }

    // Capture the nonce and wait for the matching trolley initialization.
    on_rez(integer start_param)
    {
        init_nonce = start_param;
        target_trolley = NULL_KEY;
        life_ticks = 0;
        llSetStatus(STATUS_PHYSICS, FALSE);
        init_listen = llListen(VISUAL_INIT_CHANNEL, "", NULL_KEY, "");
        llSetTimerEvent(0.10);
    }

    // Accept initialization only from the expected channel and nonce.
    listen(integer channel, string name, key id, string message)
    {
        if (channel != VISUAL_INIT_CHANNEL)
        {
            return;
        }

        list parts = llParseStringKeepNulls(message, ["|"], []);
        if (llGetListLength(parts) < 3)
        {
            return;
        }

        if (llList2String(parts, 0) != "INIT")
        {
            return;
        }

        if ((integer)llList2String(parts, 1) != init_nonce)
        {
            return;
        }

        target_trolley = (key)llList2String(parts, 2);
        llListenRemove(init_listen);
        init_listen = 0;
    }

    // Move toward the trolley and remove the visual when it expires.
    timer()
    {
        life_ticks += 1;

        if (life_ticks > 60)
        {
            llDie();
            return;
        }

        if (target_trolley == NULL_KEY)
        {
            return;
        }

        list details = llGetObjectDetails(
            target_trolley,
            [OBJECT_POS, OBJECT_ROT]
        );

        if (llGetListLength(details) < 2)
        {
            llDie();
            return;
        }

        vector trolley_position = llList2Vector(details, 0);
        rotation trolley_rotation = llList2Rot(details, 1);
        vector target_position = trolley_position + (BASKET_OFFSET * trolley_rotation);
        vector current_position = llGetPos();
        vector delta = target_position - current_position;
        float distance = llVecMag(delta);

        if (distance <= 0.25)
        {
            llDie();
            return;
        }

        llSetRegionPos(current_position + (delta * 0.35));
    }
}
