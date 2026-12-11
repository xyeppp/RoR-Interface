local PARENT_WINDOW = "OldWorldArmorySigilsPageWindowContentsChild"
TomeWindow.OldWorldArmorySigilTOC = TomeWindow.OldWorldArmorySigilTOC or {}
TomeWindow.OldWorldArmorySigilTOC.sigilButtonCount = 0

function TomeWindow.InitializeOldWorldArmorySigilsTOC()
    TomeWindow.OldWorldArmorySigilTOC.sigilButtonCount = 0
    TomeWindow.Pages[ TomeWindow.PAGE_OLD_WORLD_ARMORY_SIGILS_TOC ] = TomeWindow.NewPageData( TomeWindow.Sections.SECTION_ARMORY,
        "OldWorldArmorySigils", TomeWindow.OnShowOldWorldArmorySigilsTOC,
        TomeWindow.OnOldWorldArmorySigilsUpdateNavButtons, TomeWindow.OnOldWorldArmorySigilsPreviousPage,
        TomeWindow.OnOldWorldArmorySigilsNextPage, TomeWindow.OnOldWorldArmorySigilsMouseOverPreviousPage,
        TomeWindow.OnOldWorldArmorySigilsMouseOverNextPage )
    TomeWindow.SetPageHeaderText( TomeWindow.PAGE_OLD_WORLD_ARMORY_SIGILS_TOC, GetString( StringTables.Default.LABEL_OLD_WORLD_ARMORY ), GetString( StringTables.Default.LABEL_SIGILS ) )
    WindowRegisterEventHandler( "TomeWindow", SystemData.Events.TOME_SIGIL_TOC_UPDATED, "TomeWindow.UpdateOldWorldArmorySigilsTOC" )
    LabelSetText( PARENT_WINDOW.."ArmoryTitle", GetString( StringTables.Default.LABEL_ARMOR_SETS ) )
    LabelSetText( PARENT_WINDOW.."ArmoryDesc", GetString( StringTables.Default.TEXT_ARMOR_SETS_DESCRIPTION ) )
    LabelSetText( PARENT_WINDOW.."SigilsTitle", GetString( StringTables.Default.LABEL_SIGILS ) )
    LabelSetText( PARENT_WINDOW.."SigilsDesc", GetString( StringTables.Default.TEXT_SIGILS_DESCRIPTION ) )
    PageWindowAddPageBreak( "OldWorldArmorySigilsPageWindow", PARENT_WINDOW.."SigilPageAnchor" )
    TomeWindow.UpdateOldWorldArmorySigilsTOC()
end

function TomeWindow.OnShowOldWorldArmorySigilsTOC()
    TomeWindow.UpdateOldWorldArmorySigilsTOC()
end

function TomeWindow.BuildOldWorldArmoryTierTOC()
    local total, found, result = {}, {}, {}
    local allTotal, allFound = 0, 0
    local tocData = TomeGetOldWorldArmoryTOC() or {}
    local tierCount = TomeWindow.OldWorldArmoryTierCount or 8
    for tier = 1, tierCount do total[tier], found[tier] = 0, 0 end
    for _, setData in ipairs( tocData ) do
        allTotal = allTotal + 1
        if setData.isComplete then allFound = allFound + 1 end
        local tier = TomeWindow.GetOldWorldArmoryTier( setData.id, setData )
        if tier and tier >= 1 and tier <= tierCount then
            total[tier] = total[tier] + 1
            if setData.isComplete then found[tier] = found[tier] + 1 end
        end
    end
    for tier = 1, tierCount do result[tier] = { total = total[tier], numFound = found[tier] } end
    result.all = { total = allTotal, numFound = allFound }
    return result
end

function TomeWindow.UpdateOldWorldArmorySigilsTOC()
    local tierData = TomeWindow.BuildOldWorldArmoryTierTOC()
    local tierCount = TomeWindow.OldWorldArmoryTierCount or 8
    for tier = 1, tierCount do
        local windowName = PARENT_WINDOW.."Tier"..tier
        local data = tierData[tier]
        LabelSetText( windowName.."Name", GetStringFormat( StringTables.Default.LABEL_TIER_X, { tier } ) )
        StatusBarSetMaximumValue( windowName.."ProgressBar", math.max( 1, data.total ) )
        StatusBarSetCurrentValue( windowName.."ProgressBar", data.numFound )
        StatusBarSetForegroundTint( windowName.."ProgressBar", 255, 0, 0 )
    end
    local allWindow = PARENT_WINDOW.."All"
    LabelSetText( allWindow.."Name", L"All" )
    StatusBarSetMaximumValue( allWindow.."ProgressBar", math.max( 1, tierData.all.total ) )
    StatusBarSetCurrentValue( allWindow.."ProgressBar", tierData.all.numFound )
    StatusBarSetForegroundTint( allWindow.."ProgressBar", 255, 0, 0 )
    local sigilTOC = TomeGetSigilTOC() or {}
    local sigilName = PARENT_WINDOW.."Sigil"
    local anchor = PARENT_WINDOW.."SigilsAnchor"
    for index, sigilData in ipairs( sigilTOC ) do
        local windowName = sigilName..index
        if not DoesWindowExist( windowName ) then
            TomeWindow.OldWorldArmorySigilTOC.sigilButtonCount = TomeWindow.OldWorldArmorySigilTOC.sigilButtonCount + 1
            CreateWindowFromTemplate( windowName, "TomeSigilItem", PARENT_WINDOW )
        end
        local cell = sigilData.displayIndex - 1
        WindowClearAnchors( windowName )
        WindowAddAnchor( windowName, "bottomleft", anchor, "topleft", math.fmod( cell, 3 ) * 140, math.floor( cell / 3 ) * 130 )
        WindowSetId( windowName, sigilData.id )
        LabelSetText( windowName.."Name", sigilData.name )
        for _, fragmentData in ipairs( sigilData.fragments ) do
            local texture, x, y = GetIconData( fragmentData.iconNum )
            DynamicImageSetTexture( windowName.."Fragment"..fragmentData.index, texture, x, y )
            local tint = fragmentData.isUnlocked and 255 or 125
            WindowSetTintColor( windowName.."Fragment"..fragmentData.index, tint, tint, tint )
        end
    end
    local sigilCount = #sigilTOC
    for index = 1, TomeWindow.OldWorldArmorySigilTOC.sigilButtonCount do
        local show = index <= sigilCount
        local windowName = sigilName..index
        WindowSetShowing( windowName, show )
        if not show then WindowSetId( windowName, 0 ) end
    end
    PageWindowUpdatePages( "OldWorldArmorySigilsPageWindow" )
end

function TomeWindow.SelectSigilEntry()
    TomeWindow.SetState( TomeWindow.PAGE_SIGIL, { WindowGetId( SystemData.ActiveWindow.name ) } )
end

function TomeWindow.SelectOldWorldArmoryTOC()
    TomeWindow.OldWorldArmory.selectedTier = nil
    TomeWindow.OldWorldArmory.currentArmorSet = nil
    TomeWindow.UpdateOldWorldArmoryTOC()
    TomeWindow.SetState( TomeWindow.PAGE_OLD_WORLD_ARMORY, {} )
end

function TomeWindow.OnOldWorldArmorySigilsUpdateNavButtons()
    if TomeWindow.GetCurrentState() ~= TomeWindow.PAGE_OLD_WORLD_ARMORY_SIGILS_TOC then return end
    local page = PageWindowGetCurrentPage( "OldWorldArmorySigilsPageWindow" )
    local pages = PageWindowGetNumPages( "OldWorldArmorySigilsPageWindow" )
    local showPrevious = page > 1
    local showNext = page + 2 <= pages
    WindowSetShowing( "TomeWindowPreviousPageButton", showPrevious )
    WindowSetShowing( "TomeWindowNextPageButton", showNext )
    if showPrevious then WindowSetAlpha( "TomeWindowPreviousPageButton", 1 ) end
    if showNext then WindowSetAlpha( "TomeWindowNextPageButton", 1 ) end
end

function TomeWindow.OnOldWorldArmorySigilsPreviousPage()
    TomeWindow.FlipPageWindowBackward( "OldWorldArmorySigilsPageWindow" )
end

function TomeWindow.OnOldWorldArmorySigilsNextPage()
    TomeWindow.FlipPageWindowForward( "OldWorldArmorySigilsPageWindow" )
end

function TomeWindow.OnOldWorldArmorySigilsMouseOverPreviousPage()
    local lines = {}
    if PageWindowGetCurrentPage( "OldWorldArmorySigilsPageWindow" ) > 1 then
        lines[1] = GetString( StringTables.Default.LABEL_OLD_WORLD_ARMORY )
        lines[2] = GetString( StringTables.Default.TEXT_CONTINUED )
    end
    TomeWindow.CreateBackButtonTooltip( lines )
end

function TomeWindow.OnOldWorldArmorySigilsMouseOverNextPage()
    local lines = {}
    local page = PageWindowGetCurrentPage( "OldWorldArmorySigilsPageWindow" )
    if page + 2 <= PageWindowGetNumPages( "OldWorldArmorySigilsPageWindow" ) then
        lines[1] = GetString( StringTables.Default.LABEL_OLD_WORLD_ARMORY )
        lines[2] = GetString( StringTables.Default.TEXT_CONTINUED )
    end
    TomeWindow.CreateNextButtonTooltip( lines )
end