local PARENT_WINDOW = "OldWorldArmoryPageWindowContentsChild"

TomeWindow.OldWorldArmory = TomeWindow.OldWorldArmory or {}
TomeWindow.OldWorldArmory.armorSetButtonCount = 0
TomeWindow.OldWorldArmory.itemButtonCount = 0
TomeWindow.OldWorldArmory.currentArmorSet = nil
TomeWindow.OldWorldArmory.selectedTier = nil
TomeWindow.OldWorldArmoryTierCount = 8

-- Replace only the values after Eka corrects the spreadsheet. Never change keys.
TomeWindow.OldWorldArmoryTierById = {
    [1]=1,[2]=2,[3]=3,[4]=4,[5]=1,[6]=2,[7]=3,[8]=4,[9]=2,[10]=3,[11]=2,[12]=5,
    [13]=7,[14]=6,[15]=7,[16]=5,[17]=7,[18]=8,[19]=8,[20]=8,[21]=0,[22]=0,[23]=5,[24]=6,
    [25]=6,[26]=5,[27]=6,[28]=7,[29]=7,[30]=6,[31]=1,[32]=2,[33]=3,[34]=4,[35]=1,[36]=2,
    [37]=1,[38]=3,[39]=3,[40]=1,[41]=4,
}

function TomeWindow.GetOldWorldArmoryTier( armorSetId, setData )
    -- The server-provided tier is authoritative. The ID table is only a
    -- compatibility fallback for clients whose TOC payload is still legacy.
    local tier = setData and tonumber( setData.tier )
    if tier and tier > 0 then return tier end
    return TomeWindow.OldWorldArmoryTierById[ armorSetId ]
end

function TomeWindow.SortOldWorldArmoryTOC( tocData )
    table.sort( tocData, function( left, right )
        local leftTier = TomeWindow.GetOldWorldArmoryTier( left.id, left ) or 99
        local rightTier = TomeWindow.GetOldWorldArmoryTier( right.id, right ) or 99
        if leftTier < 1 then leftTier = 99 end
        if rightTier < 1 then rightTier = 99 end
        if leftTier ~= rightTier then return leftTier < rightTier end
        return left.id < right.id
    end )
    return tocData
end

local slotWindowMap = {
    [GameData.EquipSlots.HELM] = PARENT_WINDOW.."StaticSlotHelm",
    [GameData.EquipSlots.SHOULDERS] = PARENT_WINDOW.."StaticSlotShoulders",
    [GameData.EquipSlots.BODY] = PARENT_WINDOW.."StaticSlotBody",
    [GameData.EquipSlots.GLOVES] = PARENT_WINDOW.."StaticSlotGloves",
    [GameData.EquipSlots.BOOTS] = PARENT_WINDOW.."StaticSlotBoots",
}

local tocData = nil
local bToCInitted = false

local function HideStaticSlots()
    for _, windowName in pairs( slotWindowMap ) do WindowSetShowing( windowName, false ) end
end

local function IsStaticSlot( slotNum )
    return slotWindowMap[ slotNum ] ~= nil
end

function TomeWindow.InitializeOldWorldArmory()
    TomeWindow.OldWorldArmory.armorSetButtonCount = 0
    TomeWindow.OldWorldArmory.itemButtonCount = 0
    TomeWindow.OldWorldArmory.currentArmorSet = nil
    TomeWindow.OldWorldArmory.selectedTier = nil
    TomeWindow.Pages[ TomeWindow.PAGE_OLD_WORLD_ARMORY ] = TomeWindow.NewPageData( TomeWindow.Sections.SECTION_ARMORY,
        "OldWorldArmory", TomeWindow.OnShowOldWorldArmory, TomeWindow.OnOldWorldArmoryUpdateNavButtons,
        TomeWindow.OnOldWorldArmoryPreviousPage, TomeWindow.OnOldWorldArmoryNextPage,
        TomeWindow.OnOldWorldArmoryMouseOverPreviousPage, TomeWindow.OnOldWorldArmoryMouseOverNextPage )
    TomeWindow.SetPageHeaderText( TomeWindow.PAGE_OLD_WORLD_ARMORY, GetString( StringTables.Default.LABEL_OLD_WORLD_ARMORY ), L"" )
    WindowRegisterEventHandler( "TomeWindow", SystemData.Events.TOME_OLD_WORLD_ARMORY_TOC_UPDATED, "TomeWindow.UpdateOldWorldArmoryTOC" )
    WindowRegisterEventHandler( "TomeWindow", SystemData.Events.TOME_OLD_WORLD_ARMORY_ARMOR_SET_UPDATED, "TomeWindow.OnUpdateArmorSet" )
    LabelSetText( PARENT_WINDOW.."Title", wstring.upper( GameData.Player.career.name..L" "..GetString( StringTables.Default.LABEL_OLD_WORLD_ARMORY ) ) )
    LabelSetText( PARENT_WINDOW.."LinkDescText", GetString( StringTables.Default.TEXT_NO_ARMOR_SETS ) )
    PageWindowAddPageBreak( "OldWorldArmoryPageWindow", PARENT_WINDOW.."GuyAnchor" )
    for _, windowName in pairs( slotWindowMap ) do ButtonSetDisabledFlag( windowName.."CompletedBtn", true ) end
    HideStaticSlots()
end

function TomeWindow.OnShowOldWorldArmory( entry )
    if not bToCInitted then TomeWindow.UpdateOldWorldArmoryTOC() end
    if entry == nil or entry == 0 then
        if tocData and tocData[1] then TomeWindow.ShowArmorSet( tocData[1].id ) end
        return
    end
    TomeWindow.ShowArmorSet( entry )
end

function TomeWindow.UpdateOldWorldArmoryTOC()
    local allTocData = TomeGetOldWorldArmoryTOC() or {}
    tocData = {}
    for _, setData in ipairs( allTocData ) do
        local tier = TomeWindow.GetOldWorldArmoryTier( setData.id, setData )
        if not TomeWindow.OldWorldArmory.selectedTier or tier == TomeWindow.OldWorldArmory.selectedTier then
            table.insert( tocData, setData )
        end
    end
    tocData = TomeWindow.SortOldWorldArmoryTOC( tocData )
    local count = #tocData
    local linkName = PARENT_WINDOW.."SetLink"
    local anchor = PARENT_WINDOW.."LinkDescText"
    local rows = math.max( 1, math.ceil( count / 2 ) )
    for index, setData in ipairs( tocData ) do
        local windowName = linkName..index
        local cell = index - 1
        local column = math.floor( cell / rows )
        local row = math.fmod( cell, rows )
        if not DoesWindowExist( windowName ) then
            TomeWindow.OldWorldArmory.armorSetButtonCount = TomeWindow.OldWorldArmory.armorSetButtonCount + 1
            CreateWindowFromTemplate( windowName, "TomeOWASetButton", PARENT_WINDOW )
            ButtonSetStayDownFlag( windowName.."CompletedBtn", true )
            ButtonSetDisabledFlag( windowName.."CompletedBtn", true )
        end
        WindowClearAnchors( windowName )
        WindowAddAnchor( windowName, "topleft", anchor, "topleft", column * 225 - 25, row * 38 )
        ButtonSetPressedFlag( windowName.."CompletedBtn", setData.isComplete )
        ButtonSetText( windowName.."Text", setData.name )
        WindowSetId( windowName, setData.id )
        WindowSetShowing( windowName, true )
    end
    LabelSetText( PARENT_WINDOW.."LinkDescText", count == 0 and GetString( StringTables.Default.TEXT_NO_ARMOR_SETS ) or L"" )
    for index = 1, TomeWindow.OldWorldArmory.armorSetButtonCount do
        local show = index <= count
        local windowName = linkName..index
        WindowSetShowing( windowName, show )
        if not show then WindowSetId( windowName, 0 ) end
    end
    WindowClearAnchors( PARENT_WINDOW.."GuyAnchor" )
    if count > 0 then
        -- Anchor below the complete grid, not to the last logical entry.
        -- With an odd count the left column is one row taller than the right.
        WindowAddAnchor( PARENT_WINDOW.."GuyAnchor", "topleft", anchor, "topleft", -40, rows * 38 + 5 )
    else
        WindowAddAnchor( PARENT_WINDOW.."GuyAnchor", "bottom", anchor, "top", 0, 0 )
    end
    if not TomeWindow.OldWorldArmory.currentArmorSet and count > 0 then TomeWindow.ShowArmorSet( tocData[1].id ) end
    PageWindowUpdatePages( "OldWorldArmoryPageWindow" )
    bToCInitted = true
end

function TomeWindow.SelectArmorSet()
    TomeWindow.ShowArmorSet( WindowGetId( SystemData.ActiveWindow.name ) )
end

function TomeWindow.SelectOldWorldArmoryTier()
    local tier = tonumber( string.match( SystemData.ActiveWindow.name, "Tier(%d+)$" ) )
    if not tier then return end
    TomeWindow.OldWorldArmory.selectedTier = tier
    TomeWindow.OldWorldArmory.currentArmorSet = nil
    TomeWindow.UpdateOldWorldArmoryTOC()
    TomeWindow.SetState( TomeWindow.PAGE_OLD_WORLD_ARMORY, {} )
end

function TomeWindow.OnUpdateArmorSet( armorSetId )
    if not TomeWindow.OldWorldArmory.currentArmorSet or armorSetId ~= TomeWindow.OldWorldArmory.currentArmorSet.id then return end
    TomeWindow.ShowArmorSet( armorSetId, true )
end

function TomeWindow.ShowArmorSet( armorSetId, noAnimation )
    if not armorSetId or armorSetId == 0 then return end
    local setData = TomeGetOldWorldArmoryArmorSet( armorSetId )
    if not setData then return end
    TomeWindow.OnViewEntry( GameData.Tome.SECTION_OLD_WORLD_ARMORY, armorSetId )
    for index = 1, TomeWindow.OldWorldArmory.armorSetButtonCount do
        local windowName = PARENT_WINDOW.."SetLink"..index
        ButtonSetDisabledFlag( windowName.."Text", WindowGetId( windowName ) == armorSetId )
    end
    TomeWindow.OldWorldArmory.currentArmorSet = setData
    local itemCount = 0
    HideStaticSlots()
    TomeWindow.SetPageHeaderText( TomeWindow.PAGE_OLD_WORLD_ARMORY, GetString( StringTables.Default.LABEL_OLD_WORLD_ARMORY ), setData.name )
    local itemWindowName = PARENT_WINDOW.."ArmorSetItem"
    local anchorWindow = PARENT_WINDOW.."ItemsAnchor"
    for index, itemInfo in ipairs( setData.pieces ) do
        if itemInfo.itemData then
            local fullItemWindowName = itemWindowName
            if not IsStaticSlot( itemInfo.itemData.equipSlot ) then
                itemCount = itemCount + 1
                if not DoesWindowExist( itemWindowName..itemCount ) then
                    TomeWindow.OldWorldArmory.itemButtonCount = TomeWindow.OldWorldArmory.itemButtonCount + 1
                    CreateWindowFromTemplate( itemWindowName..itemCount, "TomeOWAItem", PARENT_WINDOW )
                    WindowAddAnchor( itemWindowName..itemCount, "bottomleft", anchorWindow, "topleft", 0, 20 )
                    ButtonSetStayDownFlag( itemWindowName..itemCount.."CompletedBtn", true )
                    ButtonSetDisabledFlag( itemWindowName..itemCount.."CompletedBtn", true )
                end
                anchorWindow = itemWindowName..itemCount
                fullItemWindowName = anchorWindow
            else
                fullItemWindowName = slotWindowMap[ itemInfo.itemData.equipSlot ]
            end
            WindowSetShowing( fullItemWindowName, true )
            WindowSetId( fullItemWindowName, index )
            LabelSetText( fullItemWindowName.."Name", itemInfo.itemData.name )
            ButtonSetPressedFlag( fullItemWindowName.."CompletedBtn", itemInfo.unlocked )
        end
    end
    for index = 1, TomeWindow.OldWorldArmory.itemButtonCount do
        local show = index <= itemCount
        local windowName = itemWindowName..index
        WindowSetShowing( windowName, show )
        if not show then WindowSetId( windowName, 0 ) end
    end
    if not noAnimation then WindowStartAlphaAnimation( "OldWorldArmoryPageWindow", Window.AnimationType.SINGLE_NO_RESET, 0, 1, TomeWindow.FADE_IN_TIME, true, 0, 0 ) end
    PageWindowUpdatePages( "OldWorldArmoryPageWindow" )
end

function TomeWindow.OnMouseOverArmorSetItem()
    if not TomeWindow.OldWorldArmory.currentArmorSet then return end
    local piece = TomeWindow.OldWorldArmory.currentArmorSet.pieces[ WindowGetId( SystemData.ActiveWindow.name ) ]
    if piece then Tooltips.CreateItemTooltip( piece.itemData, SystemData.ActiveWindow.name, Tooltips.ANCHOR_WINDOW_LEFT ) end
end

function TomeWindow.OnOldWorldArmoryUpdateNavButtons()
    if TomeWindow.GetCurrentState() ~= TomeWindow.PAGE_OLD_WORLD_ARMORY then return end
    local page = PageWindowGetCurrentPage( "OldWorldArmoryPageWindow" )
    local pages = PageWindowGetNumPages( "OldWorldArmoryPageWindow" )
    local showPrevious = page > 1
    local showNext = page + 2 <= pages
    WindowSetShowing( "TomeWindowPreviousPageButton", showPrevious )
    WindowSetShowing( "TomeWindowNextPageButton", showNext )
    if showPrevious then WindowSetAlpha( "TomeWindowPreviousPageButton", 1 ) end
    if showNext then WindowSetAlpha( "TomeWindowNextPageButton", 1 ) end
end

function TomeWindow.OnOldWorldArmoryPreviousPage() TomeWindow.FlipPageWindowBackward( "OldWorldArmoryPageWindow" ) end
function TomeWindow.OnOldWorldArmoryNextPage() TomeWindow.FlipPageWindowForward( "OldWorldArmoryPageWindow" ) end

function TomeWindow.OnOldWorldArmoryMouseOverPreviousPage()
    local lines = {}
    if PageWindowGetCurrentPage( "OldWorldArmoryPageWindow" ) > 1 then
        lines[1] = GetString( StringTables.Default.LABEL_OLD_WORLD_ARMORY )
        lines[2] = GetString( StringTables.Default.TEXT_CONTINUED )
    end
    TomeWindow.CreateBackButtonTooltip( lines )
end

function TomeWindow.OnOldWorldArmoryMouseOverNextPage()
    local lines = {}
    local page = PageWindowGetCurrentPage( "OldWorldArmoryPageWindow" )
    if page + 2 <= PageWindowGetNumPages( "OldWorldArmoryPageWindow" ) then
        lines[1] = GetString( StringTables.Default.LABEL_OLD_WORLD_ARMORY )
        lines[2] = GetString( StringTables.Default.TEXT_CONTINUED )
    end
    TomeWindow.CreateNextButtonTooltip( lines )
end
