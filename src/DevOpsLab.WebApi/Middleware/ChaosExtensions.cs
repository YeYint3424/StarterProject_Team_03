namespace DevOpsLab.WebApi.Middleware;

/// <summary>
/// Fault injection for release drills and Game Day. OFF unless configured:
///   Chaos__ErrorPercent        0..100, share of /api requests answered with 500
///   Chaos__StartAfterSeconds   seconds after start before the failures begin
/// Health endpoints are not affected - on purpose.
/// </summary>
public static class ChaosExtensions
{
    public static WebApplication UseChaos(this WebApplication app)
    {
        var errorPercent = app.Configuration.GetValue<int>("Chaos:ErrorPercent");
        if (errorPercent <= 0)
        {
            return app;
        }

        var startAfter = TimeSpan.FromSeconds(app.Configuration.GetValue<int>("Chaos:StartAfterSeconds"));
        var startedAt = DateTime.UtcNow;

        app.Logger.LogWarning(
            "CHAOS IS ON: {ErrorPercent}% of /api requests will fail, starting {StartAfterSeconds}s after start.",
            errorPercent,
            startAfter.TotalSeconds);

        app.Use(async (context, next) =>
        {
            var due = DateTime.UtcNow - startedAt >= startAfter;

            if (due
                && context.Request.Path.StartsWithSegments("/api")
                && Random.Shared.Next(100) < errorPercent)
            {
                context.Response.StatusCode = StatusCodes.Status500InternalServerError;
                await context.Response.WriteAsync("Injected failure (Chaos:ErrorPercent).");
                return;
            }

            await next(context);
        });

        return app;
    }
}