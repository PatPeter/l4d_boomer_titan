/**
 * L4D2 Boomer Titan
 *
 * Boomers (bot or player) can right-click (claw swing, IN_ATTACK2) to kill
 * common infected in front of them. Every common a boomer kills gives him one
 * stack. When the boomer dies, all of his stacks come back out as common
 * infected at the spot where he died.
 *
 * A swing kills up to boomer_titan_kills_per_swing commons inside a cone
 * in front of the boomer's eyes (boomer_titan_range / _cone), as long as
 * no wall or prop is in the way. The swing is tied to the claw's own attack
 * timer, so holding right-click kills at the normal swing rate; the cooldown
 * ConVar is an extra minimum on top of that.
 *
 * Each kill also heals the boomer by boomer_titan_health_percent of the health
 * the common had (default 100%: a full 50 HP common gives 50 HP). This can take
 * the boomer above his normal max health.
 *
 * Stacks are reset when the boomer dies (after spawning them), disconnects, or
 * a new round starts.
 *
 * ConVars (saved in cfg/sourcemod/l4d2_boomer_titan.cfg):
 *   boomer_titan_enable           "1"    1 = plugin on, 0 = off
 *   boomer_titan_range            "90"   How far a swing reaches (units, from the eyes)
 *   boomer_titan_cone             "50"   Half-angle in degrees of the swing cone
 *   boomer_titan_kills_per_swing  "1"    Most commons one swing can kill
 *   boomer_titan_cooldown         "0.5"  Minimum seconds between killing swings
 *   boomer_titan_max_spawn        "50"   Most commons a dying boomer releases
 *   boomer_titan_health_percent   "100"  % of each killed common's health the boomer gains
 *   boomer_titan_bots             "1"    1 = bot boomers collect stacks too
 *   boomer_titan_announce         "1"    1 = chat message on death, hint on each stack
 *   boomer_titan_debug            "0"    1 = print kills and spawns to the server console
 */

#include <sourcemod>
#include <sdktools>
#include <sdkhooks>

#pragma semicolon 1
#pragma newdecls required

#define TEAM_INFECTED 3
#define ZC_BOOMER     2

// Same colour scheme as l4d2_boomer_birth: \x04 green, \x05 olive, \x01 default
#define CHAT_TAG "\x04[Boomer Titan]\x01"

// Height above a common's origin that we aim at (roughly its chest)
#define COMMON_CENTER_Z 48.0

int   g_iStacks[MAXPLAYERS + 1];
float g_fNextSwing[MAXPLAYERS + 1];

ConVar g_cvEnable;
ConVar g_cvRange;
ConVar g_cvCone;
ConVar g_cvKillsPerSwing;
ConVar g_cvCooldown;
ConVar g_cvMaxSpawn;
ConVar g_cvHealthPercent;
ConVar g_cvBots;
ConVar g_cvAnnounce;
ConVar g_cvDebug;

public Plugin myinfo =
{
    name        = "L4D2 Boomer Titan",
    author      = "",
    description = "Boomers claw common infected to death and release them all when they die",
    version     = "1.2",
    url         = ""
};

public void OnPluginStart()
{
    g_cvEnable = CreateConVar("boomer_titan_enable", "1",
        "1 = boomers can kill commons with right-click and release them on death, 0 = off.",
        FCVAR_NOTIFY, true, 0.0, true, 1.0);
    g_cvRange = CreateConVar("boomer_titan_range", "90",
        "How far a boomer's swing reaches, in units from his eyes.",
        FCVAR_NOTIFY, true, 16.0, true, 500.0);
    g_cvCone = CreateConVar("boomer_titan_cone", "50",
        "Half-angle in degrees of the cone in front of the boomer that a swing hits.",
        FCVAR_NOTIFY, true, 1.0, true, 180.0);
    g_cvKillsPerSwing = CreateConVar("boomer_titan_kills_per_swing", "1",
        "Most common infected one swing can kill (closest first).",
        FCVAR_NOTIFY, true, 1.0, true, 30.0);
    g_cvCooldown = CreateConVar("boomer_titan_cooldown", "0.5",
        "Minimum seconds between swings that can kill, on top of the claw's own swing rate.",
        FCVAR_NOTIFY, true, 0.0, true, 10.0);
    g_cvMaxSpawn = CreateConVar("boomer_titan_max_spawn", "50",
        "Most common infected a dying boomer releases, no matter how many stacks he has.",
        FCVAR_NOTIFY, true, 1.0, true, 200.0);
    g_cvHealthPercent = CreateConVar("boomer_titan_health_percent", "100",
        "Percent of each killed common's health the boomer gains (can go above his max health). 0 = none.",
        FCVAR_NOTIFY, true, 0.0, true, 1000.0);
    g_cvBots = CreateConVar("boomer_titan_bots", "1",
        "1 = bot boomers can also kill commons and collect stacks, 0 = only human boomers.",
        FCVAR_NOTIFY, true, 0.0, true, 1.0);
    g_cvAnnounce = CreateConVar("boomer_titan_announce", "1",
        "1 = announce releases in chat and show the boomer his stacks, 0 = stay quiet.",
        FCVAR_NOTIFY, true, 0.0, true, 1.0);
    g_cvDebug = CreateConVar("boomer_titan_debug", "0",
        "1 = print kills and spawns to the server console.",
        FCVAR_NONE, true, 0.0, true, 1.0);

    // Creates cfg/sourcemod/l4d2_boomer_titan.cfg on first load
    AutoExecConfig(true, "l4d2_boomer_titan");

    HookEvent("player_death", Event_PlayerDeath);
    HookEvent("round_start", Event_RoundStart, EventHookMode_PostNoCopy);
}

public void OnClientDisconnect(int client)
{
    ResetClient(client);   // bot slots get reused, so never leave stale stacks
}

public void OnMapStart()
{
    for (int i = 1; i <= MaxClients; i++)
        ResetClient(i);
}

void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
    for (int i = 1; i <= MaxClients; i++)
        ResetClient(i);
}

void ResetClient(int client)
{
    g_iStacks[client] = 0;
    g_fNextSwing[client] = 0.0;
}

void DebugMsg(const char[] format, any ...)
{
    if (!g_cvDebug.BoolValue) return;
    char buffer[256];
    VFormat(buffer, sizeof(buffer), format, 2);
    PrintToServer("[BoomerTitan] %s", buffer);
}

// ---------------------------------------------------------------------------
// Right-click: kill commons
// ---------------------------------------------------------------------------

public Action OnPlayerRunCmd(int client, int &buttons, int &impulse, float vel[3], float angles[3], int &weapon)
{
    if (!(buttons & IN_ATTACK2)) return Plugin_Continue;
    if (!g_cvEnable.BoolValue) return Plugin_Continue;
    if (!IsLiveBoomer(client)) return Plugin_Continue;
    if (!g_cvBots.BoolValue && IsFakeClient(client)) return Plugin_Continue;

    float now = GetGameTime();
    if (now < g_fNextSwing[client]) return Plugin_Continue;

    // Only count the tick the claw actually swings: OnPlayerRunCmd runs before
    // the weapon thinks, so if its next swing time has passed, it swings now.
    int claw = GetEntPropEnt(client, Prop_Send, "m_hActiveWeapon");
    if (claw <= MaxClients || !IsValidEntity(claw)) return Plugin_Continue;
    if (GetEntPropFloat(claw, Prop_Send, "m_flNextSecondaryAttack") > now) return Plugin_Continue;

    g_fNextSwing[client] = now + g_cvCooldown.FloatValue;

    int healthTaken;
    int killed = SwingAtCommons(client, healthTaken);
    if (killed > 0)
    {
        g_iStacks[client] += killed;

        int gain = RoundToNearest(float(healthTaken) * g_cvHealthPercent.FloatValue / 100.0);
        if (gain > 0)
            SetEntityHealth(client, GetClientHealth(client) + gain);

        DebugMsg("%N killed %d common(s) (%d HP), gained %d HP (now %d), has %d stack(s).",
            client, killed, healthTaken, gain, GetClientHealth(client), g_iStacks[client]);
        if (g_cvAnnounce.BoolValue && !IsFakeClient(client))
            PrintHintText(client, "Stacks: %d", g_iStacks[client]);
    }
    return Plugin_Continue;
}

bool IsLiveBoomer(int client)
{
    return client > 0 && client <= MaxClients
        && IsClientInGame(client)
        && GetClientTeam(client) == TEAM_INFECTED
        && IsPlayerAlive(client)
        && !GetEntProp(client, Prop_Send, "m_isGhost")
        && GetEntProp(client, Prop_Send, "m_zombieClass") == ZC_BOOMER;
}

/**
 * Kills up to kills_per_swing living commons in the swing cone, closest first.
 * Returns how many died; healthTaken gets the total health they had before dying.
 */
int SwingAtCommons(int client, int &healthTaken)
{
    float eye[3], ang[3], fwd[3];
    GetClientEyePosition(client, eye);
    GetClientEyeAngles(client, ang);
    GetAngleVectors(ang, fwd, NULL_VECTOR, NULL_VECTOR);

    float range = g_cvRange.FloatValue;
    float minDot = Cosine(DegToRad(g_cvCone.FloatValue));
    int maxKills = g_cvKillsPerSwing.IntValue;

    // Collect every common that can be hit, then kill the closest ones
    ArrayList targets = new ArrayList(2);   // [distance, entity]
    int ent = -1;
    while ((ent = FindEntityByClassname(ent, "infected")) != -1)
    {
        if (GetEntProp(ent, Prop_Data, "m_iHealth") <= 0) continue;   // already dying

        float pos[3];
        GetEntPropVector(ent, Prop_Data, "m_vecAbsOrigin", pos);
        pos[2] += COMMON_CENTER_Z;

        float dir[3];
        SubtractVectors(pos, eye, dir);
        float dist = GetVectorLength(dir);
        if (dist > range) continue;

        if (dist > 1.0)
        {
            NormalizeVector(dir, dir);
            if (GetVectorDotProduct(dir, fwd) < minDot) continue;
        }

        if (!CanSee(eye, pos)) continue;

        int idx = targets.Push(dist);
        targets.Set(idx, ent, 1);
    }

    targets.Sort(Sort_Ascending, Sort_Float);

    int killed = 0;
    healthTaken = 0;
    for (int i = 0; i < targets.Length && killed < maxKills; i++)
    {
        int common = targets.Get(i, 1);
        int health = GetEntProp(common, Prop_Data, "m_iHealth");
        if (KillCommon(client, common))
        {
            killed++;
            healthTaken += health;
        }
    }
    delete targets;
    return killed;
}

/**
 * True if nothing solid (world or props) is between the eyes and the common.
 * Players and other commons don't block.
 */
bool CanSee(const float eye[3], const float pos[3])
{
    Handle tr = TR_TraceRayFilterEx(eye, pos, MASK_SHOT_HULL, RayType_EndPoint, TraceFilter_WorldOnly);
    bool blocked = TR_DidHit(tr);
    delete tr;
    return !blocked;
}

bool TraceFilter_WorldOnly(int entity, int contentsMask, any data)
{
    if (entity >= 1 && entity <= MaxClients) return false;   // players
    if (entity > MaxClients && IsValidEntity(entity))
    {
        char cls[16];
        GetEntityClassname(entity, cls, sizeof(cls));
        if (StrEqual(cls, "infected") || StrEqual(cls, "witch")) return false;
    }
    return true;
}

/**
 * Deals lethal damage to a common. The game may ignore damage from an infected
 * attacker, so if the common survives, the hit is repeated from the world.
 * Returns true if the common died.
 */
bool KillCommon(int client, int common)
{
    if (!IsValidEntity(common)) return false;

    int health = GetEntProp(common, Prop_Data, "m_iHealth");
    float damage = float(health) + 100.0;
    float pos[3];
    GetEntPropVector(common, Prop_Data, "m_vecAbsOrigin", pos);

    SDKHooks_TakeDamage(common, client, client, damage, DMG_CLUB, -1, NULL_VECTOR, pos);
    if (IsCommonDead(common)) return true;

    DebugMsg("Common %d ignored damage from %N, retrying from the world.", common, client);
    SDKHooks_TakeDamage(common, 0, 0, damage, DMG_CLUB, -1, NULL_VECTOR, pos);
    return IsCommonDead(common);
}

bool IsCommonDead(int common)
{
    return !IsValidEntity(common) || GetEntProp(common, Prop_Data, "m_iHealth") <= 0;
}

// ---------------------------------------------------------------------------
// Death: release the stacks
// ---------------------------------------------------------------------------

void Event_PlayerDeath(Event event, const char[] name, bool dontBroadcast)
{
    int victim = GetClientOfUserId(event.GetInt("userid"));
    if (victim <= 0 || victim > MaxClients || !IsClientInGame(victim)) return;

    int stacks = g_iStacks[victim];
    ResetClient(victim);
    if (stacks <= 0 || !g_cvEnable.BoolValue) return;
    if (GetClientTeam(victim) != TEAM_INFECTED) return;

    int count = stacks;
    int max = g_cvMaxSpawn.IntValue;
    if (count > max) count = max;

    float pos[3];
    GetClientAbsOrigin(victim, pos);
    DebugMsg("%N died with %d stack(s), releasing %d common(s).", victim, stacks, count);

    // Spawn a moment later so the boomer's explosion is out of the way
    DataPack dp;
    CreateDataTimer(0.2, Timer_Release, dp, TIMER_FLAG_NO_MAPCHANGE);
    dp.WriteCell(GetClientUserId(victim));
    dp.WriteCell(count);
    dp.WriteFloat(pos[0]);
    dp.WriteFloat(pos[1]);
    dp.WriteFloat(pos[2]);
}

Action Timer_Release(Handle timer, DataPack dp)
{
    dp.Reset();
    int userid = dp.ReadCell();
    int count = dp.ReadCell();
    float origin[3];
    origin[0] = dp.ReadFloat();
    origin[1] = dp.ReadFloat();
    origin[2] = dp.ReadFloat() + 10.0;

    int spawned = SpawnCommons(origin, count);
    DebugMsg("Spawned %d of %d commons.", spawned, count);

    if (spawned > 0 && g_cvAnnounce.BoolValue)
    {
        int client = GetClientOfUserId(userid);
        char who[MAX_NAME_LENGTH];
        if (client > 0 && IsClientInGame(client))
            GetClientName(client, who, sizeof(who));
        else
            strcopy(who, sizeof(who), "A boomer");

        PrintToChatAll("%s \x05%s\x01 burst and released \x04%d\x01 %s!",
            CHAT_TAG, who, spawned, spawned == 1 ? "common" : "commons");
    }
    return Plugin_Stop;
}

/**
 * Spawns commons in rings around origin, pulling each spot back from walls.
 * Returns how many were created.
 */
int SpawnCommons(const float origin[3], int count)
{
    int spawned = 0;
    int ring = 0, inRing = 0;
    int perRing = 8;

    for (int i = 0; i < count; i++)
    {
        if (inRing >= perRing)
        {
            ring++;
            inRing = 0;
            perRing = 8 * (ring + 1);
        }

        float radius = 40.0 + 35.0 * float(ring);
        float rad = DegToRad(360.0 / float(perRing) * float(inRing) + 22.5 * float(ring));
        inRing++;

        float pos[3];
        pos[0] = origin[0] + Cosine(rad) * radius;
        pos[1] = origin[1] + Sine(rad) * radius;
        pos[2] = origin[2];
        ClampToOpenSpace(origin, pos);

        int common = CreateEntityByName("infected");
        if (common == -1)
        {
            DebugMsg("Could not create common infected.");
            continue;
        }
        float ang[3];
        ang[1] = GetRandomFloat(0.0, 360.0);
        TeleportEntity(common, pos, ang, NULL_VECTOR);
        DispatchSpawn(common);
        ActivateEntity(common);
        spawned++;
    }
    return spawned;
}

/**
 * If a wall is between origin and pos, moves pos back to just in front of it.
 */
void ClampToOpenSpace(const float origin[3], float pos[3])
{
    Handle tr = TR_TraceRayFilterEx(origin, pos, MASK_NPCSOLID_BRUSHONLY, RayType_EndPoint, TraceFilter_WorldOnly);
    if (TR_DidHit(tr))
    {
        float end[3], dir[3];
        TR_GetEndPosition(end, tr);
        SubtractVectors(origin, end, dir);
        float len = GetVectorLength(dir);
        if (len > 16.0)
        {
            NormalizeVector(dir, dir);
            ScaleVector(dir, 16.0);
            AddVectors(end, dir, pos);
        }
        else
        {
            pos[0] = origin[0];
            pos[1] = origin[1];
            pos[2] = origin[2];
        }
    }
    delete tr;
}
