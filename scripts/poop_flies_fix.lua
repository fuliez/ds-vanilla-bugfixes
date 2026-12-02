-- ============================================================================
-- poop_flies_fix.lua (v1.2.0)
-- 修复《饥荒：单机版》全 DLC（本体 / 巨人国 / 海难 / 哈姆雷特）中
-- 粪肥（poop）与鸟粪（guano）放入箱子/容器后仍偶尔发出苍蝇嗡嗡声的底层 Bug：
--
-- 根因：
--   1. 原版/RoG/SW 的 poop 与全版本（含哈姆雷特）的 guano 在构造时已调用
--      inst.flies = inst:SpawnChild("flies")，而 OnDropped 回调未判重、未清理
--      旧引用就再次覆盖赋值 inst.flies = inst:SpawnChild("flies")。
--   2. 当 PeriodicSpawner（牦牛/大象/蝙蝠/猴子等排泄）或 Unwrappable（打包纸拆包）
--      在 SpawnPrefab 后立即调用 OnDropped() 时，第 1 个 flies 子实体脱离 inst.flies
--      引用并永久残留在 inst.children 中。
--   3. 拾取或存入箱子时，OnPickup / OnPutInInventory 仅删除第 2 个 flies；由于
--      EntityScript:RemoveFromScene() 不会向 children 传播 inlimbo，残留的孤儿
--      flies 动画虽随父级隐藏，但 flies:IsInLimbo() 仍为 false，玩家离开箱子 >=3 格
--      时其 playerprox.onfar 即播放 "dontstarve/common/flies" 嗡嗡声。
--
-- 修复机制（双层防护，零每帧开销，不写存档）：
--   1. 源头去重与全生命周期清理（poop / guano）：
--      通过事件监听（ondropped / onpickup / onputininventory / enterlimbo /
--      exitlimbo / onignite）确保地面未燃烧态最多仅保留 1 个有效 flies 子实体，
--      入包/入箱/入 limbo/燃烧时彻底清理 inst.flies 及 inst.children 中全部 flies；
--      exitlimbo 采用 DoTaskInTime(0) 延迟校验，容器间移动物品零额外实体开销。
--   2. 苍蝇实体兜底防护（flies）：
--      包装 playerprox.onfar，向上追溯父级链（含嵌套容器）；若父级处于 limbo /
--      INTERIOR_LIMBO / 持有态则强制静音，若直接父级为已持有/入箱物品则自动销毁
--      泄漏苍蝇（对哈姆雷特室内非物品父级如猪头/粪堆仅静音不销毁）。
-- ============================================================================

local PoopFliesFix = {}

local TARGET_PREFABS = { "poop", "guano" }
local MAX_PARENT_DEPTH = 8

local function KillFliesSound(flies_inst)
    if flies_inst ~= nil and flies_inst:IsValid() and flies_inst.SoundEmitter ~= nil then
        flies_inst.SoundEmitter:KillSound("flies")
    end
end

local function CancelDeferredSync(inst)
    if inst._vb_flies_task ~= nil then
        inst._vb_flies_task:Cancel()
        inst._vb_flies_task = nil
    end
end

local function IsEntityOrAncestorInLimboOrHeld(inst)
    local cur = inst
    local depth = 0
    while cur ~= nil and depth < MAX_PARENT_DEPTH do
        if cur:IsInLimbo() or cur:HasTag("INLIMBO") or cur:HasTag("INTERIOR_LIMBO") then
            return true
        end
        local inv = cur.components and cur.components.inventoryitem or nil
        if inv ~= nil and inv:IsHeld() then
            return true
        end
        cur = cur.parent
        depth = depth + 1
    end
    return false
end

local function ShouldHaveFlies(inst)
    if inst == nil or not inst:IsValid() then
        return false
    end
    if IsEntityOrAncestorInLimboOrHeld(inst) then
        return false
    end
    if inst:HasTag("thrown") or inst:HasTag("sunken") then
        return false
    end
    if inst.components.burnable ~= nil and inst.components.burnable:IsBurning() then
        return false
    end
    return true
end

local function RemoveAllFlies(inst)
    if inst == nil then
        return
    end

    CancelDeferredSync(inst)

    local tracked = inst.flies
    inst.flies = nil

    if tracked ~= nil and type(tracked) == "table" and tracked.IsValid ~= nil and tracked:IsValid() then
        KillFliesSound(tracked)
        tracked:Remove()
    end

    local children = inst.children
    if children ~= nil then
        local extras = nil
        for child in pairs(children) do
            if child ~= nil and child.prefab == "flies" then
                if extras == nil then
                    extras = {}
                end
                extras[#extras + 1] = child
            end
        end
        if extras ~= nil then
            for i = 1, #extras do
                local child = extras[i]
                if child:IsValid() then
                    KillFliesSound(child)
                    child:Remove()
                end
            end
        end
    end
end

local function EnsureFlies(inst)
    if inst == nil or not inst:IsValid() then
        return
    end

    if not ShouldHaveFlies(inst) then
        RemoveAllFlies(inst)
        return
    end

    local keeper = inst.flies
    if keeper ~= nil and (not keeper:IsValid() or keeper.prefab ~= "flies" or keeper.parent ~= inst) then
        if keeper:IsValid() and keeper.prefab == "flies" and (keeper.parent == nil or keeper.parent == inst) then
            KillFliesSound(keeper)
            keeper:Remove()
        end
        keeper = nil
        inst.flies = nil
    end

    local children = inst.children
    if children ~= nil then
        local extras = nil
        for child in pairs(children) do
            if child ~= nil and child.prefab == "flies" then
                if keeper == nil and child:IsValid() then
                    keeper = child
                    inst.flies = child
                elseif child ~= keeper then
                    if extras == nil then
                        extras = {}
                    end
                    extras[#extras + 1] = child
                end
            end
        end
        if extras ~= nil then
            for i = 1, #extras do
                local child = extras[i]
                if child:IsValid() then
                    KillFliesSound(child)
                    child:Remove()
                end
            end
        end
    end

    if keeper == nil then
        inst.flies = inst:SpawnChild("flies")
    end
end

local function ScheduleEnsureFlies(inst)
    if inst == nil or not inst:IsValid() then
        return
    end
    CancelDeferredSync(inst)
    inst._vb_flies_task = inst:DoTaskInTime(0, function(target)
        target._vb_flies_task = nil
        EnsureFlies(target)
    end)
end

local function OnPoopDropped(inst)
    CancelDeferredSync(inst)
    EnsureFlies(inst)
end

local function OnPoopShouldClearFlies(inst)
    RemoveAllFlies(inst)
end

local function OnPoopExitLimbo(inst)
    ScheduleEnsureFlies(inst)
end

local function PatchPoopOrGuano(inst)
    if inst == nil or inst._vb_poop_flies_patched then
        return
    end
    inst._vb_poop_flies_patched = true

    -- 监听事件而非覆盖 SetOn*Fn，保证与全 DLC 回调（含哈姆雷特猪镇粪便管理）及第三方 Mod 零冲突
    inst:ListenForEvent("ondropped", OnPoopDropped)
    inst:ListenForEvent("onpickup", OnPoopShouldClearFlies)
    inst:ListenForEvent("onputininventory", OnPoopShouldClearFlies)
    inst:ListenForEvent("enterlimbo", OnPoopShouldClearFlies)
    inst:ListenForEvent("exitlimbo", OnPoopExitLimbo)
    inst:ListenForEvent("onignite", OnPoopShouldClearFlies)

    -- 海难/哈姆雷特猴王威尔伯投掷粪肥保护：防止 inst.flies 为 nil 时崩溃并清净残留苍蝇
    local throwable = inst.components.throwable
    if throwable ~= nil and type(throwable.onthrown) == "function" then
        local old_onthrown = throwable.onthrown
        throwable.onthrown = function(thrown_inst, ...)
            local used_dummy = false
            if thrown_inst.flies == nil or (thrown_inst.flies.IsValid ~= nil and not thrown_inst.flies:IsValid()) then
                -- 原版 onthrown 第 54 行无判空直接调用 inst.flies:Remove()
                thrown_inst.flies = { Remove = function() end }
                used_dummy = true
            end
            old_onthrown(thrown_inst, ...)
            if used_dummy and type(thrown_inst.flies) == "table" and thrown_inst.flies.IsValid == nil then
                thrown_inst.flies = nil
            end
            RemoveAllFlies(thrown_inst)
        end
    end

    -- 构造完成后的下一帧兜底校准一次（覆盖读档入箱或第三方 Mod 非常规构造路径）
    ScheduleEnsureFlies(inst)
end

-- 检查苍蝇及其父级链是否处于隐藏/持有态
-- 返回值：should_silence, should_remove_leaked
local function CheckFliesParentState(flies_inst)
    if flies_inst == nil or not flies_inst:IsValid() then
        return true, false
    end

    if flies_inst:IsInLimbo() or flies_inst:HasTag("INLIMBO") or flies_inst:HasTag("INTERIOR_LIMBO") then
        return true, false
    end

    local direct_parent = flies_inst.parent
    local parent_inv = direct_parent ~= nil and direct_parent.components ~= nil and direct_parent.components.inventoryitem or nil
    local direct_parent_is_held = parent_inv ~= nil and parent_inv:IsHeld()
    local direct_parent_non_interior_limbo = direct_parent ~= nil
        and parent_inv ~= nil
        and (direct_parent:IsInLimbo() or direct_parent:HasTag("INLIMBO"))
        and not direct_parent:HasTag("INTERIOR_LIMBO")

    local cur = direct_parent
    local depth = 0
    while cur ~= nil and depth < MAX_PARENT_DEPTH do
        local inv = cur.components and cur.components.inventoryitem or nil
        if cur:IsInLimbo() or cur:HasTag("INLIMBO") or cur:HasTag("INTERIOR_LIMBO") or (inv ~= nil and inv:IsHeld()) then
            return true, (direct_parent_is_held or direct_parent_non_interior_limbo)
        end
        cur = cur.parent
        depth = depth + 1
    end

    return false, false
end

local function PatchFlies(inst)
    if inst == nil or inst._vb_flies_guard_patched then
        return
    end
    inst._vb_flies_guard_patched = true

    local playerprox = inst.components and inst.components.playerprox or nil
    if playerprox == nil then
        return
    end

    local old_onfar = playerprox.onfar
    playerprox:SetOnPlayerFar(function(flies_inst)
        local should_silence, should_remove = CheckFliesParentState(flies_inst)
        if should_silence then
            KillFliesSound(flies_inst)
            if should_remove and flies_inst:IsValid() then
                local parent = flies_inst.parent
                if parent ~= nil and parent.flies == flies_inst then
                    parent.flies = nil
                end
                flies_inst:Remove()
            end
            return
        end

        if old_onfar ~= nil then
            old_onfar(flies_inst)
        end
    end)
end

function PoopFliesFix.Init(env)
    for i = 1, #TARGET_PREFABS do
        env.AddPrefabPostInit(TARGET_PREFABS[i], PatchPoopOrGuano)
    end
    env.AddPrefabPostInit("flies", PatchFlies)
end

return PoopFliesFix
