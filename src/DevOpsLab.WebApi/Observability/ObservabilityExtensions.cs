using System.Reflection;
using Prometheus;
using Serilog;
using Serilog.Events;

namespace DevOpsLab.WebApi.Observability;

/// <summary>
/// Correlation id -> HTTP metrics -> request log: the order that works.
/// </summary>
public static class ObservabilityExtensions
{
    /// <summary>"0.3.0+4f2a9c1…" (what the SDK writes) -> "0.3.0".</summary>
    public static string ApplicationVersion { get; } =
        (typeof(ObservabilityExtensions).Assembly
            .GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion ?? "0.0.0")
        .Split('+')[0];

    // Always 1. Its only job is the label: "which version is this process?"
    private static readonly Gauge BuildInfo = Metrics.CreateGauge(
        "devopslab_build_info",
        "Always 1. The version label says which release this process is running.",
        "version");

    public static WebApplication UseObservability(this WebApplication app)
    {
        BuildInfo.WithLabels(ApplicationVersion).Set(1);

        app.UseCorrelationId();
        app.UseHttpMetrics();

        app.UseSerilogRequestLogging(options =>
        {
            // A 5xx is an error. Health checks and scrapes arrive every few
            // seconds: Verbose, i.e. not logged - they would drown the rest.
            options.GetLevel = (httpContext, _, exception) =>
                exception is not null || httpContext.Response.StatusCode >= 500
                    ? LogEventLevel.Error
                    : IsNoise(httpContext.Request.Path)
                        ? LogEventLevel.Verbose
                        : LogEventLevel.Information;

            // The route TEMPLATE ("/api/products/{id:guid}"), not the path:
            // one value per endpoint, so it can be filtered and counted.
            options.EnrichDiagnosticContext = (diagnosticContext, httpContext) =>
            {
                var endpoint = (httpContext.GetEndpoint() as RouteEndpoint)?.RoutePattern.RawText;
                diagnosticContext.Set("endpoint", endpoint ?? "(no endpoint)");
            };
        });

        return app;
    }

    /// <summary>GET /metrics, in the Prometheus text format.</summary>
    public static IEndpointRouteBuilder MapObservability(this IEndpointRouteBuilder endpoints)
    {
        endpoints.MapMetrics();
        return endpoints;
    }

    private static bool IsNoise(PathString path) =>
        path.StartsWithSegments("/healthz") || path.StartsWithSegments("/metrics");
}
