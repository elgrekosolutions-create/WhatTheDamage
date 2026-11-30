-- Addon compartment (minimap addons menu) entry. Left-click: data explorer, Shift-click: log,
-- Right-click: options. The round minimap icon (UI/MinimapButton.lua) and /wtd do the same.
-- (The old square draggable button was removed in 0.19.2: the minimap icon replaces it.)
local _, ns = ...

-- referenced by ## AddonCompartmentFunc in the .toc
function WhatTheDamage_OnCompartmentClick(_, mouse)
    ns.OnIconClick(mouse)
end
