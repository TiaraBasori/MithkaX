package x.empty.mithka

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.content.pm.PackageManager
import android.os.Build

/** Launcher activity-alias state shared by the activity and the boot receiver. */
internal object LauncherIcons {
    private const val PENDING_LAUNCHER_ICON = "pending"

    fun aliases(packageName: String): Map<String, String> = mapOf(
        "default" to "$packageName.MainActivityDefault",
        "white" to "$packageName.MainActivityWhite",
        "blue" to "$packageName.MainActivityBlue",
        "purple" to "$packageName.MainActivityPurple",
        "pixel" to "$packageName.MainActivityPixel",
        "aurora" to "$packageName.MainActivityAurora",
        "prism" to "$packageName.MainActivityPrism",
        "signal" to "$packageName.MainActivitySignal",
        "pilot" to "$packageName.MainActivityPilot",
        "headphones" to "$packageName.MainActivityHeadphones",
        "winter" to "$packageName.MainActivityWinter",
        "astronaut" to "$packageName.MainActivityAstronaut",
        "crown" to "$packageName.MainActivityCrown",
        "party" to "$packageName.MainActivityParty",
        "sleepy" to "$packageName.MainActivitySleepy",
        "heart" to "$packageName.MainActivityHeart",
        "coffee" to "$packageName.MainActivityCoffee",
        "detective" to "$packageName.MainActivityDetective",
        "gamer" to "$packageName.MainActivityGamer",
        "fishing" to "$packageName.MainActivityFishing",
        "pixel_neutral" to "$packageName.MainActivityPixelNeutral",
        "pixel_gradient" to "$packageName.MainActivityPixelGradient",
        "letter_m_neutral" to "$packageName.MainActivityLetterMNeutralAlt",
        "letter_m_gradient" to "$packageName.MainActivityLetterMGradient",
        "mithkax_default" to "$packageName.MainActivityMithkaXDefaultAlt",
        "mithkax_green" to "$packageName.MainActivityMithkaXGreen",
        "mithkax_flame" to "$packageName.MainActivityMithkaXFlame",
        "mithkax_default_night" to "$packageName.MainActivityMithkaXDefaultNight",
        "mithkax_green_night" to "$packageName.MainActivityMithkaXGreenNight",
        "mithkax_flame_night" to "$packageName.MainActivityMithkaXFlameNight",
        "skateboard" to "$packageName.MainActivitySkateboard",
        "surfboard" to "$packageName.MainActivitySurfboard",
        "basketball" to "$packageName.MainActivityBasketball",
        "football" to "$packageName.MainActivityFootball",
        "tennis" to "$packageName.MainActivityTennis",
        "skiing" to "$packageName.MainActivitySkiing",
        "painter" to "$packageName.MainActivityPainter",
        "guitar" to "$packageName.MainActivityGuitar",
        "drummer" to "$packageName.MainActivityDrummer",
        "photographer" to "$packageName.MainActivityPhotographer",
        "magician" to "$packageName.MainActivityMagician",
        "chef" to "$packageName.MainActivityChef",
        "reader" to "$packageName.MainActivityReader",
        "scientist" to "$packageName.MainActivityScientist",
        "gardener" to "$packageName.MainActivityGardener",
        "mail-carrier" to "$packageName.MainActivityMailCarrier",
        "pirate" to "$packageName.MainActivityPirate",
        "dragon" to "$packageName.MainActivityDragon",
        "bubblegum" to "$packageName.MainActivityBubblegum",
        "raincoat" to "$packageName.MainActivityRaincoat",
        "noodles" to "$packageName.MainActivityNoodles",
        "ice-cream" to "$packageName.MainActivityIceCream",
        "sunflower" to "$packageName.MainActivitySunflower",
        "ninja" to "$packageName.MainActivityNinja",
        "high-five" to "$packageName.MainActivityHighFive",
        "hug" to "$packageName.MainActivityHug",
        "seesaw" to "$packageName.MainActivitySeesaw",
        "dance" to "$packageName.MainActivityDance",
        "pillow-fight" to "$packageName.MainActivityPillowFight",
        "snowball" to "$packageName.MainActivitySnowball",
        "parade" to "$packageName.MainActivityParade",
        "choir" to "$packageName.MainActivityChoir",
        "stack" to "$packageName.MainActivityStack",
        "picnic" to "$packageName.MainActivityPicnic",
        "paper-planes" to "$packageName.MainActivityPaperPlanes",
        "stargazing" to "$packageName.MainActivityStargazing",
    )

    // The manifest-enabled alias MithkaX ships with: the Mithka X default mark.
    // Its COMPONENT NAME is historical and must never be renamed.
    fun primordial(packageName: String): ComponentName =
        ComponentName(packageName, "$packageName.MainActivityLetterMNeutral")

    fun prefs(context: Context): SharedPreferences =
        context.getSharedPreferences("mithka_launcher_icon", Context.MODE_PRIVATE)

    fun pending(context: Context, packageName: String): String? =
        prefs(context).getString(PENDING_LAUNCHER_ICON, null)
            ?.takeIf { aliases(packageName).containsKey(it) }

    fun active(context: Context, packageName: String): List<String> {
        val intent = Intent(Intent.ACTION_MAIN)
            .addCategory(Intent.CATEGORY_LAUNCHER)
            .setPackage(packageName)
        val activeClasses = context.packageManager.queryIntentActivities(intent, 0)
            .mapTo(mutableSetOf()) { it.activityInfo.name }
        return aliases(packageName).filterValues { it in activeClasses }.keys.toList()
    }

    fun apply(context: Context, target: String) {
        val pkg = context.packageName
        val aliases = aliases(pkg)

        // Every launcher alias ships manifest-disabled, so STATE_DEFAULT would
        // resolve to disabled: the selected alias must always be set ENABLED
        // explicitly, or the app is left with no launcher entry at all.
        val changes = linkedMapOf<ComponentName, Int>()
        val selected = ComponentName(pkg, aliases.getValue(target))
        changes[selected] = PackageManager.COMPONENT_ENABLED_STATE_ENABLED

        // Enable the selected entry BEFORE retiring the previous ones, on
        // every Android version: a launcher treats a package whose only
        // enabled entry disappeared as an update that removed the entry —
        // it drops the home-screen cell and re-adds the new entry as a fresh
        // install. One write that swaps the two never leaves that window
        // (the atomic setComponentEnabledSettings call below is one
        // transaction on Android 13+, and the ordered map puts the
        // selected entry first on older versions too).
        for (key in active(context, pkg)) {
            if (key == target) continue
            val component = ComponentName(pkg, aliases.getValue(key))
            changes[component] = if (key == "default") {
                PackageManager.COMPONENT_ENABLED_STATE_DISABLED
            } else {
                PackageManager.COMPONENT_ENABLED_STATE_DEFAULT
            }
        }

        // The manifest-enabled primordial alias (MainActivityLetterMNeutral)
        // lives outside aliases() but still carries a LAUNCHER intent-filter.
        // Leave it enabled and a second home-screen icon appears beside the
        // chosen one — disable it unless it is the target (it never is, since
        // it is not in aliases).
        val primordial = primordial(pkg)
        if (selected != primordial) {
            changes[primordial] = PackageManager.COMPONENT_ENABLED_STATE_DISABLED
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            context.packageManager.setComponentEnabledSettings(changes.map { (component, state) ->
                PackageManager.ComponentEnabledSetting(component, state, PackageManager.DONT_KILL_APP)
            })
        } else {
            for ((component, state) in changes) {
                context.packageManager.setComponentEnabledSetting(
                    component,
                    state,
                    PackageManager.DONT_KILL_APP,
                )
            }
        }
        // The pending write must be committed before a quit path can kill
        // this process mid-switch.
        prefs(context).edit().remove(PENDING_LAUNCHER_ICON).commit()
    }

    fun repair(context: Context) {
        val pkg = context.packageName
        val active = active(context, pkg)
        val pending = pending(context, pkg)
        when {
            active.isEmpty() -> {
                apply(context, pending ?: "mithkax_default")
                if (active(context, pkg).isEmpty()) {
                    // Last resort: the manifest-enabled primordial alias is the
                    // only entry guaranteed to exist; force it on so the app is
                    // launchable.
                    context.packageManager.setComponentEnabledSetting(
                        primordial(pkg),
                        PackageManager.COMPONENT_ENABLED_STATE_ENABLED,
                        PackageManager.DONT_KILL_APP,
                    )
                }
            }
            active.size > 1 -> apply(
                context,
                pending ?: (active.firstOrNull { it != "default" } ?: "default"),
            )
        }
    }
}
