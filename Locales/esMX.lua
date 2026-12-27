if GetLocale() ~= "esMX" then return end
local L = select(2, ...).L

L["All %d APIs used by the addon are present."] = "Las %d API que usa el AddOn están presentes."
L["Tracked: %d crafts/reagents from recipes, %d watched by hand, %d ignored."] = "Seguidos: %d creaciones/componentes de recetas, %d agregados a mano, %d ignorados."
L["vendor"] = "vendedor"
L["Rates %s: 12h %.1f%%, 24h %.1f%%, 48h %.1f%% of the vendor price%s."] = "Tarifas %s: 12 h %.1f%%, 24 h %.1f%%, 48 h %.1f%% del precio del vendedor%s."
L["  Tied: you both ask %s each"] = "  Empate: ambos piden %s por unidad"
L["%d the vendor pays more for"] = "%d por los que el vendedor paga más"
L["Tradable items in your bags and bank worth selling now. Items you bought on the AH or crafted: when selling now beats what you paid, after the 5% AH cut (the % column is the profit). Looted or gathered items (nothing paid): above usual, nobody else selling, the market falling, or no better time this week. Price = now, each; Gray x20 = how many you have."] = "Objetos de tus bolsas y banco que se pueden comerciar y que vale la pena vender ahora. Los que compraste en la casa de subastas o creaste: cuando vender ahora supera lo que pagaste, tras la comisión del 5% (la columna % es la ganancia). Los obtenidos como botín o recolectados (sin costo): más caros de lo habitual, sin otros vendedores, con el mercado a la baja o sin un momento mejor esta semana. Precio = ahora, por unidad; x20 en gris = cuántos tienes."
L["Your recipes whose sale (after the 5% AH cut) beats the reagent cost right now."] = "Tus recetas cuya venta (tras la comisión del 5%) supera ahora mismo el costo de los componentes."
L["Not enough prices in the last two weeks for a chart yet. Each visit to the AH adds a point."] = "Aún no hay precios suficientes en las últimas dos semanas para un gráfico. Cada visita a la casa de subastas agrega un punto."
L["Open the Auction House: Auction Tides records a sample every time you're there (and whenever another addon scans)."] = "Abre la casa de subastas: Auction Tides registra una muestra cada vez que estás allí (y siempre que otro AddOn escanee)."
L["   Some reagents have no AH or vendor price yet. Sold by a vendor? Open its shop once."] = "   Algunos componentes aún no tienen precio de subasta ni de vendedor. ¿Los vende un vendedor? Abre su tienda una vez."
L["Every visit to the Auction House adds a price sample for your reagents, your crafts and every gathered material. Full scans by other addons count too."] = "Cada visita a la casa de subastas agrega una muestra de precio de tus componentes, tus creaciones y todos los materiales recolectados. Los escaneos completos de otros AddOns también cuentan."
L["No reagents yet.\n\nOpen your profession windows (to learn your recipes' reagents) or let a full AH scan run: gathered materials (herbs, ore, leather, cloth...) are picked up automatically."] = "Aún no hay componentes.\n\nAbre tus ventanas de profesión (para conocer los componentes de tus recetas) o deja que termine un escaneo completo: los materiales recolectados (hierbas, minerales, cuero, tela...) se agregan solos."
L["Every listing on the AH (the server allows one every 15 minutes, shared with other addons)."] = "Todas las subastas de la casa de subastas (el servidor permite un escaneo cada 15 minutos, compartido con otros AddOns)."
