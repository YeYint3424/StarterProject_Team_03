using System.Text.RegularExpressions;
using Serilog.Context;

namespace DevOpsLab.WebApi.Observability;

/// <summary>
/// Gives every request ONE id and puts it on every log line the request writes.
/// Keeps an id the caller sent; generates one otherwise; returns it in the response.
/// </summary>
public sealed partial class CorrelationIdMiddleware
{
    public const string HeaderName = "X-Correlation-ID";

    private readonly RequestDelegate _next;

    public CorrelationIdMiddleware(RequestDelegate next) => _next = next;

    public async Task InvokeAsync(HttpContext context)
    {
        var correlationId = FromRequest(context) ?? Guid.NewGuid().ToString("N");

        // The problem+json body of an error already carries traceId =
        // TraceIdentifier. Make it the same id.
        context.TraceIdentifier = correlationId;

        context.Response.OnStarting(() =>
        {
            context.Response.Headers[HeaderName] = correlationId;
            return Task.CompletedTask;
        });

        using (LogContext.PushProperty("correlationId", correlationId))
        {
            await _next(context);
        }
    }

    /// <summary>
    /// A header is input from outside. Accept it only if it is short and made of
    /// harmless characters - otherwise a caller could write anything into our logs.
    /// </summary>
    private static string? FromRequest(HttpContext context)
    {
        var value = context.Request.Headers[HeaderName].ToString();
        return SafeId().IsMatch(value) ? value : null;
    }

    [GeneratedRegex("^[A-Za-z0-9._-]{8,64}$")]
    private static partial Regex SafeId();
}

public static class CorrelationIdMiddlewareExtensions
{
    public static IApplicationBuilder UseCorrelationId(this IApplicationBuilder app)
        => app.UseMiddleware<CorrelationIdMiddleware>();
}
