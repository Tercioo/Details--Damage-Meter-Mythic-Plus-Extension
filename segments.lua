
local Details = Details
local _

---@type string, private
local tocFileName, private = ...
local addon = private.addon

---@type detailsframework
local detailsFramework = DetailsFramework

--constants
--after the totals are readable, how many seconds to wait for names and spec icons before building the run anyway
local MAX_WAIT_FOR_SECRET_VALUES = 10
local GROUP_UNITS = {"player", "party1", "party2", "party3", "party4"}
--the devourer demon hunter spec (1480) has two icons, swapping between them is a fallback for framework versions that only know one
local SPEC_ICON_PAIR_A = 7455385
local SPEC_ICON_PAIR_B = 7455386

---is secret value?
---@param value any
---@param fallback any
---@return any
local readValue = function(value, fallback)
    if issecretvalue(value) then
        return fallback
    end

    if value == nil then
        return fallback
    end

    return value
end

---returns the group unit id of a player guid, nil when the player isn't in the group anymore
---@param guid string
---@return string?
local getGroupUnitFromGUID = function(guid)
    for index, unitId in ipairs(GROUP_UNITS) do
        local unitGUID = readValue(UnitGUID(unitId), nil)
        if unitGUID == guid then
            return unitId
        end
    end
end

---returns the spec id of a spec icon, nil when the icon is secret or unknown
---@param specIcon any
---@return number?
local getSpecIdFromIcon = function(specIcon)
    specIcon = readValue(specIcon, nil)
    if not specIcon then
        return
    end

    local specInfo = detailsFramework:GetSpecInfoFromSpecIcon(specIcon)
    if not specInfo then
        if specIcon == SPEC_ICON_PAIR_B then
            specInfo = detailsFramework:GetSpecInfoFromSpecIcon(SPEC_ICON_PAIR_A)

        elseif specIcon == SPEC_ICON_PAIR_A then
            specInfo = detailsFramework:GetSpecInfoFromSpecIcon(SPEC_ICON_PAIR_B)
        end
    end

    if specInfo then
        return specInfo.specId
    end
end

---returns the spec id of a player from the spec cache or from the group unit, nil when unknown
---@param guid string
---@return number?
local getSpecIdFromGUID = function(guid)
    local specId = readValue(private.Details:GetSpecFromSerial(guid), 0)
    if specId > 0 then
        return specId
    end

    local unitId = getGroupUnitFromGUID(guid)
    if unitId == "player" then
        local specIndex = C_SpecializationInfo.GetSpecialization()
        if specIndex then
            specId = C_SpecializationInfo.GetSpecializationInfo(specIndex)
        end

    elseif unitId then
        specId = GetInspectSpecialization(unitId)
    end

    specId = readValue(specId, 0)
    if specId > 0 then
        return specId
    end
end

---reads who a damage meter source is, values the game keeps secret are looked up from the group or the spec cache
---returns nil when the source isn't a player or when the player can't be identified, that row is then skipped
---death rows only need a name, like before this change
---@param source damagemeter_combat_source
---@param isDeathRow boolean?
---@return segmentsourceidentity?
local readSourceIdentity = function(source, isDeathRow)
    local guid = readValue(source.sourceGUID, nil)
    local specIcon = source.specIconID

    --meter rows need a player id, and sources without a spec icon aren't players
    local isMissingPlayerData = not guid or not specIcon
    if not isDeathRow and isMissingPlayerData then
        return
    end

    local name = source.name
    if issecretvalue(name) then
        name = nil
        if guid then
            local unitId = getGroupUnitFromGUID(guid)
            if unitId then
                name = readValue(private.Details:GetFullName(unitId), nil)
            end
        end
    end

    if not name then
        return
    end

    local class = source.classFilename
    if issecretvalue(class) then
        class = "UNKNOW"
        if guid then
            local englishClass = select(2, GetPlayerInfoByGUID(guid))
            class = readValue(englishClass, "UNKNOW")
        end
    end

    local specId = getSpecIdFromIcon(specIcon)
    specIcon = readValue(specIcon, nil)
    if not specId and guid then
        specId = getSpecIdFromGUID(guid)
        if specId and not specIcon then
            specIcon = readValue(select(4, GetSpecializationInfoByID(specId)), nil)
        end
    end

    --zero means unknown, the scoreboard expects a number
    if not specIcon then
        specIcon = 0
    end

    if not specId then
        specId = 0
    end

    ---@type segmentsourceidentity
    local identity = {
        guid = guid,
        name = name,
        class = class,
        specIcon = specIcon,
        specId = specId,
    }
    return identity
end

---returns the sources of a damage meter type, an empty list when the game has no session of that type
---@param segments table[]
---@param index number
---@return damagemeter_combat_source[]
local getSources = function(segments, index)
    local segment = segments[index]
    if not segment then
        return {}
    end

    return segment.combatSources
end

---builds one row of the run, an error only loses that row instead of the whole run
---@param rowFunction fun(source: damagemeter_combat_source)
---@param source damagemeter_combat_source
local buildRowProtected = function(rowFunction, source)
    local isOkay, errorText = pcall(rowFunction, source)
    if not isOkay then
        private.log("CreateOBFS skipped a row: ", errorText)
    end
end

---copies the spells of a player into a spell container, spells with a secret id are skipped
---@param damageMeterType number
---@param guid string
---@param spellContainer table
local copySpells = function(damageMeterType, guid, spellContainer)
    local spells = private.Segments.GetActorSpells(damageMeterType, guid)
    for index, thisSpell in ipairs(spells.combatSpells) do
        local spellId = readValue(thisSpell.spellID, nil)
        if spellId then
            local spellTable = spellContainer:GetOrCreateSpell(spellId)
            spellTable.total = readValue(thisSpell.totalAmount, 0)
            spellTable.id = spellId
            spellTable.counter = 1
        end
    end
end

private.Segments = {
    serverTicker = nil,

    IsServerInCombat = function()
        --test 1
        local combat1 = C_DamageMeter.GetCombatSessionFromType(0, 0)
        assert(combat1, "Failed to get combat session for type 0, 0")
        local maxValue = combat1.maxValue
        if issecretvalue(maxValue) then
            return true
        end
        if (combat1.combatSources and combat1.combatSources[1] and issecretvalue(combat1.combatSources[1].totalAmount)) then
            return true
        end

        --test 2
        local combat2 = C_DamageMeter.GetCombatSessionFromType(1, 0)
        assert(combat2, "Failed to get combat session for type 1, 0")
        maxValue = combat2.maxValue
        if issecretvalue(maxValue) then
            return true
        end
        if (combat2.combatSources and combat2.combatSources[1] and issecretvalue(combat2.combatSources[1].totalAmount)) then
            return true
        end

        return false
    end,

    --true when a player id, name, class, spec icon or amount used to build the run is still secret by the game
    HasSecretValues = function()
        local segments = private.Segments.GetAllCombatTypes()
        for segmentIndex, segment in ipairs(segments) do
            for sourceIndex, source in ipairs(segment.combatSources) do
                local isGUIDSecret = issecretvalue(source.sourceGUID)
                local isNameSecret = issecretvalue(source.name)
                local isClassSecret = issecretvalue(source.classFilename)
                local isSpecIconSecret = issecretvalue(source.specIconID)
                local isAmountSecret = issecretvalue(source.totalAmount)
                if isGUIDSecret or isNameSecret or isClassSecret or isSpecIconSecret or isAmountSecret then
                    return true
                end
            end
        end

        return false
    end,

    --calls CreateOBFS once the game ended combat and the values used to build the run are readable
    WaitServerDropCombat = function()
        if not private.Segments.serverTicker then
            --when the totals first became readable
            local readableSince
            private.Segments.serverTicker = C_Timer.NewTicker(0.1, function()
                if private.Segments.IsServerInCombat() then
                    return
                end

                if not readableSince then
                    readableSince = GetTime()
                end

                --names and spec icons can stay secret after the totals are readable, give them a few seconds
                if private.Segments.HasSecretValues() then
                    local secondsWaited = GetTime() - readableSince
                    if secondsWaited < MAX_WAIT_FOR_SECRET_VALUES then
                        return
                    end

                    private.log("CreateOBFS: some values are still secret, building the run anyway.")
                end

                private.Segments.serverTicker:Cancel()
                private.Segments.serverTicker = nil
                private.Segments.CreateOBFS()
            end)
        end
    end,

    GetAllCombatTypes = function()
        local result = {}
        for i = 0, 10 do
            local segment = C_DamageMeter.GetCombatSessionFromType(0, i)
            if segment then
                result[#result + 1] = segment
            end
        end
        return result
    end,

    ---usage: local hasRecap, events, maxHealth, link = Details222.Recap.GetRecapInfo(12345)
    ---@param id number
    ---@return boolean
    ---@return deathrecapeventinfo[]
    ---@return number
    ---@return string
    GetRecapInfo = function(id)
        local dr = C_DeathRecap
        local hasDeathRecap = dr.HasRecapEvents(id)
        if hasDeathRecap then
            local thisRecap = dr.GetRecapEvents(id)
            local maxHealth = dr.GetRecapMaxHealth(id)
            return true, thisRecap, maxHealth, dr.GetRecapLink(id)
        end
        return false
    end,

    UnpackDeathEvent = function(deathEvent)
		local evType = deathEvent[1]
		local spellId = deathEvent[2]
		local amount = deathEvent[3] --amount of damage or heal
		local eventTime = deathEvent[4] --time()
		local heathPercent = deathEvent[5]
		local sourceName = deathEvent[6]
		local absorbed = deathEvent[7]
		local spellSchool = deathEvent[8]
		local friendlyFire = deathEvent[9]
		local overkill = deathEvent[10] --amount of damage overkill, -1 if the hit did not killed the target
		local criticalHit = deathEvent[11]
		local crushing = deathEvent[12]

		return evType, spellId, amount, eventTime, heathPercent, sourceName, absorbed, spellSchool, friendlyFire, overkill, criticalHit, crushing
	end,

    UnpackDeathTable = function(deathTable)
        local deathEvents = deathTable[1]
        local deathTime = deathTable[2]
        local playerName = deathTable[3]
        local playerClass = deathTable[4]
        local playerMaxHealth = deathTable[5]
        local deathTimeString = deathTable[6]
        local lastCooldown = deathTable.last_cooldown
        local deathCombatTime = deathTable.dead_at
        local spec = deathTable.spec

        return playerName, playerClass, deathTime, deathCombatTime, deathTimeString, playerMaxHealth, deathEvents, lastCooldown, spec
    end,

	--specId is optional, when given it is used instead of looking up the spec from the icon
	--values the game keeps secret are replaced with empty ones, they can't be compared or saved
	CreateDeathLogTable = function(actorName, actorClass, specIcon, deathRecap, maxHealth, specId)
		local firstEvent = deathRecap[1] or {timestamp = time()}
		local timeOfDeath = readValue(firstEvent.timestamp, time())
		local minutes, seconds = floor(timeOfDeath/60), floor(timeOfDeath%60)
		local deathTimeString = minutes .. "m " .. seconds .. "s"
		local deathEvents = {}
		maxHealth = readValue(maxHealth, 0)

		if not specId or specId == 0 then
			specId = getSpecIdFromIcon(specIcon)
		end

		local deathLog = {
			deathEvents, --1
			timeOfDeath, --2
			actorName, --3
			actorClass, --4
			maxHealth, --5
			deathTimeString, --6
			["dead"] = true,
			["last_cooldown"] = nil,
			["dead_at"] = timeOfDeath,
			["spec"] = specId,
		}

		for i = 1, #deathRecap do
			local deathEvent = deathRecap[i]
			local currentHealth = readValue(deathEvent.currentHP, 0)
			local healthPercent = 0
			if maxHealth > 0 then
				healthPercent = currentHealth / maxHealth
			end

			deathEvents[#deathEvents+1] = {
				readValue(deathEvent.event, nil), --evType
				readValue(deathEvent.spellId, 0), --spellId
				readValue(deathEvent.amount, 0), --amount
				readValue(deathEvent.timestamp, timeOfDeath), --eventTime
				healthPercent, --heathPercent
				readValue(deathEvent.sourceName, ""), --sourceName
				readValue(deathEvent.absorbed, 0), --absorbed
				readValue(deathEvent.spellSchool, 0), --spellSchool
				0, --deathEvent.friendlyFire, --friendlyFire
				readValue(deathEvent.overkill, -1), --overkill
				readValue(deathEvent.critical, false), --criticalHit
				readValue(deathEvent.crushing, false) --crushing
			}
		end

		return deathLog
	end,

    CreateDetailsCombat = function()
        local container = {
			tipo = 1,
			combatId = 1,
			---@type actor[]
			_ActorTable = {},
			---@type table<string, number>
			_NameIndexTable = {}, --points to the index in the _ActorTable

            ListActors = function(self)
                return ipairs(self._ActorTable)
            end,

            GetSpellList = function(self)
                return self.spells._ActorTable
            end,

            GetOrCreateActor = function(self, actorSerial, actorName, actorFlags, isPlayer, tempo) --ãctor ~actor
                local alreadyExistsActorIndex = self._NameIndexTable[actorName]
                if alreadyExistsActorIndex then
                    return self._ActorTable[alreadyExistsActorIndex]
                end

                if not actorSerial then
                    return
                end

                local actor = {
                    damage_from = {},
                    tempo = tempo,
                }

                self._ActorTable[#self._ActorTable + 1] = actor
                self._NameIndexTable[actorName] = #self._ActorTable
                actor.IsPlayer = function()
                    return true
                end
                actor.Name = function()
                    return actorName
                end
                actor.GetGUID = function()
                    return actorSerial
                end
                actor.Spec = function()
                    return actor.spec
                end
                actor.Tempo = function()
                    -- there is inline combat calcs in Details!, here it just return the combat time
                    return actor.tempo
                end
                actor.Class = function()
                    return actor.classe
                end
                actor.GetActorSpells = function()
                    return actor.spells._ActorTable
                end
                actor.spells = {
                    GetOrCreateSpell = function(spellContainer, spellId)
                        local spell = {
                            targets = {},
                        }
                        spell.id = spellId or 1
                        spellContainer._ActorTable[spellId or 1] = spell
                        return spell
                    end,
                    _ActorTable = {},
                }
                actor.spells_damage_avoidable = {
                    GetOrCreateSpell = function(spellContainer, spellId)
                        local spell = {
                            targets = {},
                        }
                        spell.id = spellId or 1
                        spellContainer._ActorTable[spellId or 1] = spell
                        return spell
                    end,
                    _ActorTable = {},
                }
                actor.interrupt_spells = {
                    GetOrCreateSpell = function(spellContainer, spellId)
                        local spell = {
                            targets = {},
                        }
                        spell.id = spellId or 1
                        spellContainer._ActorTable[spellId or 1] = spell
                        return spell
                    end,
                    _ActorTable = {},
                }
                actor.dispell_spells = {
                    GetOrCreateSpell = function(spellContainer, spellId)
                        local spell = {
                            targets = {},
                        }
                        spell.id = spellId or 1
                        spellContainer._ActorTable[spellId or 1] = spell
                        return spell
                    end,
                    _ActorTable = {},
                }

                return actor
            end
        }

        local zoneName, instanceType, _, _, _, _, _, zoneMapID = GetInstanceInfo()

        local newCombat = { --~combat
            GetContainer = function(self, i)
                return self[i]
            end,

            GetCombatTime = function(self)
                return self.combatTime
            end,

            GetCombatUID = function(self)
                return self.combatId
            end,

            --[[
            GetPlayerDeaths = function(self, unitName)
                local deaths = 0
                for i = 1, #self.last_events_tables do
                    local deathLog = self.last_events_tables[i]
                    if deathLog.name == unitName then
                        deaths = deaths + 1
                    end
                end
                return deaths
            end,
            --]]

            GetPlayerDeaths = function(self, deadPlayerName)
                local allDeaths = self:GetDeaths()
                local deaths = {}

                for i = 1, #allDeaths do
                    local thisDeath = allDeaths[i]
                    local thisPlayerName = thisDeath[3]
                    if (deadPlayerName == thisPlayerName) then
                        deaths[#deaths+1] = thisDeath
                    end
                end

                return deaths
            end,

            GetDeaths = function(self)
                return self.last_events_tables
            end,

            detailsFramework.table.copy({}, container),
            detailsFramework.table.copy({}, container),
            detailsFramework.table.copy({}, container),
            detailsFramework.table.copy({}, container),
            combat_counter = 1,

            GetDamageTakenBySpells = function(self, unitName)
                ---@type actordamage?
                local actor = self:GetContainer(1):GetOrCreateActor(nil, unitName)
                if (not actor) then
                    return {}
                end

                ---@type spell_hit_player[]
                local spellsThatHitThisPlayer = {}

                for damagerName in pairs (actor.damage_from) do
                    local damagerObject = self:GetContainer(1):GetActor(damagerName)
                    if (damagerObject) then
                        for spellId, spellTable in pairs(damagerObject:GetSpellList()) do
                            if (spellTable.targets and spellTable.targets[actor:Name()]) then
                                local amount = spellTable.targets[actor:Name()]
                                if (amount > 0) then
                                    ---@type spell_hit_player
                                    local spellThatHitThePlayer = {
                                        spellId = spellId,
                                        amount = amount,
                                        damagerName = damagerObject:Name(),
                                    }
                                    spellsThatHitThisPlayer[#spellsThatHitThisPlayer+1] = spellThatHitThePlayer
                                end
                            end
                        end
                    end
                end

                table.sort(spellsThatHitThisPlayer, function(t1, t2) return t1.amount > t2.amount end)

                return spellsThatHitThisPlayer
            end,

            --start/end time (duration)
            data_fim = 0,
            data_inicio = 0,
            tempo_start = time(),
            compressed_charts = {},
            boss_hp = 1,
            bossTimers = {},
            trinketProcs = {},
            ---@type table<actorname, string>
            playerTalents = {},
            ---@type table<actorname, table<spellname, number>>
            amountCasts = {},
            last_events_tables = {},
            player_last_events = {},
            raid_roster = {},
            frags = {},
            frags_need_refresh = false,
            alternate_power = {},
            TimeData = {},
            PhaseData = {{1, 1}, damage = {}, heal = {}, damage_section = {}, heal_section = {}}, --[1] phase number [2] phase started
            spells_cast_timeline = {},
            aura_timeline = {},
            cleu_timeline = {},
            cleu_events = {
                n = 1 --event counter
            },
            totals = {
                0, --dano
                0, --cura
                {--e_energy
                    [0] = 0, --mana
                    [1] = 0, --rage
                    [3] = 0, --energy (rogues cat)
                    [6] = 0, --runepower (dk)
                    alternatepower = 0,
                },
                {--misc
                    cc_break = 0, --armazena quantas quebras de CC
                    ress = 0, --armazena quantos pessoas ele reviveu
                    interrupt = 0, --armazena quantos interrupt a pessoa deu
                    dispell = 0, --armazena quantos dispell esta pessoa recebeu
                    dead = 0, --armazena quantas vezes essa pessia morreu
                    cooldowns_defensive = 0, --armazena quantos cooldowns a raid usou
                    buff_uptime = 0, --armazena quantos cooldowns a raid usou
                    debuff_uptime = 0 --armazena quantos cooldowns a raid usou
                },

                --avoid using this values bellow, they aren't updated by the parser, only on demand by a user interaction.
                    voidzone_damage = 0,
                    frags_total = 0,
                --end
            },
            totals_grupo = {
                0, --dano
                0, --cura
                {--e_energy
                    [0] = 0, --mana
                    [1] = 0, --rage
                    [3] = 0, --energy (rogues cat)
                    [6] = 0, --runepower (dk)
                    alternatepower = 0,
                },
                {--misc
                    cc_break = 0, --armazena quantas quebras de CC
                    ress = 0, --armazena quantos pessoas ele reviveu
                    interrupt = 0, --armazena quantos interrupt a pessoa deu
                    dispell = 0, --armazena quantos dispell esta pessoa recebeu
                    dead = 0, --armazena quantas vezes essa oessia morreu
                    cooldowns_defensive = 0, --armazena quantos cooldowns a raid usou
                    buff_uptime = 0,
                    debuff_uptime = 0
                }
            },
            zoneName = zoneName,
            mapId = zoneMapID,
            instance_type = instanceType,
            is_challenge = true,
        }

        return newCombat
    end,

    GetCombatActors = function(combat)
        return combat.combatSources
    end,

    GetActorSpells = function(damageMeterType, sourceGUID) --~spell ~spells
        local result = C_DamageMeter.GetCombatSessionSourceFromType(0, damageMeterType, sourceGUID)
        return result
    end,

    --builds the run from the game's damage meter and hands it to the scoreboard
    CreateOBFS = function()
        ---@type combat
        local currentCombat = private.Segments.CreateDetailsCombat()
        local segments = private.Segments.GetAllCombatTypes()

        --the run duration is used when the game keeps the combat time secret
        local lastRunData = addon.profile.last_run_data
        local runDuration = lastRunData.end_time - lastRunData.start_time
        local tempo = readValue(segments[1].durationSeconds, runDuration)
        currentCombat.combatTime = tempo
        currentCombat.combatId = math.random(10000, 500000)

        local damageContainer = currentCombat:GetContainer(1)
        local healingContainer = currentCombat:GetContainer(2)
        local utilityContainer = currentCombat:GetContainer(4)

        --every row reads the player with readSourceIdentity and every amount with readValue,
        --so secret values never reach a table key or a comparison
        --every row is protected, an error in one row loses that row and the run is still saved

        --damage done
        for index, source in ipairs(getSources(segments, 1)) do
            buildRowProtected(function(thisActor)
                local identity = readSourceIdentity(thisActor)
                if not identity then
                    return
                end

                local totalAmount = readValue(thisActor.totalAmount, 0)
                local actor = damageContainer:GetOrCreateActor(identity.guid, identity.name, 0x512, true, tempo)
                actor.nome = identity.name
                actor.total = totalAmount
                actor.classe = identity.class
                actor.last_dps = readValue(thisActor.amountPerSecond, 0)
                actor.specIcon = identity.specIcon
                actor.serial = identity.guid
                actor.grupo = true
                actor.spec = identity.specId

                currentCombat.totals[1] = currentCombat.totals[1] + totalAmount
                currentCombat.totals_grupo[1] = currentCombat.totals_grupo[1] + totalAmount

                copySpells(Enum.DamageMeterType.DamageDone, identity.guid, actor.spells)
            end, source)
        end

        --damage taken
        for index, source in ipairs(getSources(segments, 8)) do
            buildRowProtected(function(thisActor)
                local identity = readSourceIdentity(thisActor)
                if not identity then
                    return
                end

                local actor = damageContainer:GetOrCreateActor(identity.guid, identity.name, 0x512, true, tempo)
                actor.nome = identity.name
                actor.damage_taken = readValue(thisActor.totalAmount, 0)
                actor.damage_taken_ps = readValue(thisActor.amountPerSecond, 0)
                actor.classe = identity.class
                actor.specIcon = identity.specIcon
                actor.serial = identity.guid
                actor.grupo = true

                --the damage done row may have set the spec already
                if not actor.spec or actor.spec == 0 then
                    actor.spec = identity.specId
                end

                --actor damage taken to fill actor.damage_from
            end, source)
        end

        --avoidable damage taken
        for index, source in ipairs(getSources(segments, 9)) do
            buildRowProtected(function(thisActor)
                local identity = readSourceIdentity(thisActor)
                if not identity then
                    return
                end

                local actor = damageContainer:GetOrCreateActor(identity.guid, identity.name, 0x512, true, tempo)
                actor.nome = identity.name
                actor.damage_taken_avoidable = readValue(thisActor.totalAmount, 0)
                actor.damage_taken_ps_avoidable = readValue(thisActor.amountPerSecond, 0)
                actor.classe = identity.class
                actor.specIcon = identity.specIcon
                actor.serial = identity.guid
                actor.grupo = true

                --the damage done row may have set the spec already
                if not actor.spec or actor.spec == 0 then
                    actor.spec = identity.specId
                end

                copySpells(Enum.DamageMeterType.AvoidableDamageTaken, identity.guid, actor.spells_damage_avoidable)
            end, source)
        end

        --healing done
        for index, source in ipairs(getSources(segments, 3)) do
            buildRowProtected(function(thisActor)
                local identity = readSourceIdentity(thisActor)
                if not identity then
                    return
                end

                local totalAmount = readValue(thisActor.totalAmount, 0)
                local actor = healingContainer:GetOrCreateActor(identity.guid, identity.name, 0x512, true, tempo)
                actor.nome = identity.name
                actor.total = totalAmount
                actor.classe = identity.class
                actor.last_hps = readValue(thisActor.amountPerSecond, 0)
                actor.specIcon = identity.specIcon
                actor.serial = identity.guid
                actor.grupo = true

                currentCombat.totals[2] = currentCombat.totals[2] + totalAmount
                currentCombat.totals_grupo[2] = currentCombat.totals_grupo[2] + totalAmount

                copySpells(Enum.DamageMeterType.HealingDone, identity.guid, actor.spells)
            end, source)
        end

        --absorbs
        for index, source in ipairs(getSources(segments, 5)) do
            buildRowProtected(function(thisActor)
                local identity = readSourceIdentity(thisActor)
                if not identity then
                    return
                end

                ---@type actorheal
                local actor = healingContainer:GetOrCreateActor(identity.guid, identity.name, 0x512, true, tempo)
                actor.nome = identity.name
                actor.totalabsorb = readValue(thisActor.totalAmount, 0)
                actor.totalabsorb_ps = readValue(thisActor.amountPerSecond, 0)
                actor.classe = identity.class
                actor.specIcon = identity.specIcon
                actor.serial = identity.guid
                actor.grupo = true
            end, source)
        end

        --interrupts
        for index, source in ipairs(getSources(segments, 6)) do
            buildRowProtected(function(thisActor)
                local identity = readSourceIdentity(thisActor)
                if not identity then
                    return
                end

                ---@type actorutility
                local actor = utilityContainer:GetOrCreateActor(identity.guid, identity.name, 0x512, true, tempo)
                actor.interrupt_cast_overlap = 0
                actor.interrupt_targets = {}
                actor.interrompeu_oque = {}

                actor.nome = identity.name
                actor.interrupt = readValue(thisActor.totalAmount, 0)
                actor.classe = identity.class
                actor.specIcon = identity.specIcon
                actor.serial = identity.guid
                actor.grupo = true

                currentCombat.totals[4].interrupt = currentCombat.totals[4].interrupt + 1
                currentCombat.totals_grupo[4].interrupt = currentCombat.totals_grupo[4].interrupt + 1

                copySpells(Enum.DamageMeterType.Interrupts, identity.guid, actor.interrupt_spells)
            end, source)
        end

        --dispels
        for index, source in ipairs(getSources(segments, 7)) do
            buildRowProtected(function(thisActor)
                local identity = readSourceIdentity(thisActor)
                if not identity then
                    return
                end

                ---@type actorutility
                local actor = utilityContainer:GetOrCreateActor(identity.guid, identity.name, 0x512, true, tempo)
                actor.dispell_targets = {}
                actor.dispell_oque = {}

                actor.nome = identity.name
                actor.dispell = readValue(thisActor.totalAmount, 0)
                actor.classe = identity.class
                actor.specIcon = identity.specIcon
                actor.serial = identity.guid
                actor.grupo = true

                currentCombat.totals[4].dispell = currentCombat.totals[4].dispell + 1
                currentCombat.totals_grupo[4].dispell = currentCombat.totals_grupo[4].dispell + 1

                copySpells(Enum.DamageMeterType.Dispels, identity.guid, actor.dispell_spells)
            end, source)
        end

        --deaths
        for index, source in ipairs(getSources(segments, 10)) do
            buildRowProtected(function(thisActor)
                local deathRecapId = readValue(thisActor.deathRecapID, nil)
                if not deathRecapId then
                    return
                end

                local hasDeathRecap, events, maxHealth = private.Segments.GetRecapInfo(deathRecapId)
                if not hasDeathRecap then
                    return
                end

                local identity = readSourceIdentity(thisActor, true)
                if not identity then
                    return
                end

                local deathLog = private.Segments.CreateDeathLogTable(identity.name, identity.class, identity.specIcon, events, maxHealth, identity.specId)
                table.insert(currentCombat.last_events_tables, deathLog)
            end, source)
        end

        --tempo

        --currentCombat:SetDate(session.startDate, session.endDate)
        --currentCombat:SetStartTime(session.startTime)
        --currentCombat:SetEndTime(session.endTime)

        --here, need to call something to copy the segment
        addon.ApocalypseSegmentCreated(currentCombat)
    end
}



