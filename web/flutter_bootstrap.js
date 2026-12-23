{{flutter_js}}
{{flutter_build_config}}

function markGoalXStartup(stage) {
  try {
    const timing = window.performance;
    if (timing && typeof timing.mark === "function") {
      timing.mark("goalx.startup." + stage);
    }
  } catch (_) {
    // Diagnostics must never prevent the application from starting.
  }
}

async function retireLegacyFlutterServiceWorker() {
  if (!("serviceWorker" in navigator)) return true;

  const registrations = await navigator.serviceWorker.getRegistrations();
  const hadController = navigator.serviceWorker.controller !== null;
  await Promise.all(registrations.map((registration) => registration.unregister()));

  if ("caches" in window) {
    const cacheNames = await caches.keys();
    await Promise.all(
      cacheNames
        .filter((name) => name.startsWith("flutter-"))
        .map((name) => caches.delete(name)),
    );
  }

  if (hadController && sessionStorage.getItem("goalx-sw-retired") !== "1") {
    sessionStorage.setItem("goalx-sw-retired", "1");
    window.location.reload();
    return false;
  }
  return true;
}

async function startGoalX() {
  markGoalXStartup("bootstrap_started");
  if (!(await retireLegacyFlutterServiceWorker())) return;
  markGoalXStartup("service_worker_retired");

  const config = /* goalx-static-config */ {};
  return _flutter.loader.load({
    config,
    onEntrypointLoaded: async function onEntrypointLoaded(engineInitializer) {
      markGoalXStartup("entrypoint_loaded");
      try {
        setSplashStatus("Starting GoalX…");
        const appRunner = await engineInitializer.initializeEngine(config);
        markGoalXStartup("engine_initialized");
        setSplashStatus("Preparing your dashboard…");
        await appRunner.runApp();
        markGoalXStartup("run_app_completed");
        requestAnimationFrame(() => requestAnimationFrame(() => {
          markGoalXStartup("splash_release_requested");
          removeSplashFromWeb();
        }));
      } catch (error) {
        showSplashError();
        throw error;
      }
    },
  });
}

startGoalX().catch(showSplashError);
