using System.Net;
using DevOpsLab.IntegrationTests.Infrastructure;
using Xunit;

namespace DevOpsLab.IntegrationTests.Api;

public sealed class ObservabilityTests : IClassFixture<ApiFactory>
{
    private const string Header = "X-Correlation-ID";
    private readonly ApiFactory _factory;

    public ObservabilityTests(ApiFactory factory) => _factory = factory;

    [Fact]
    public async Task Every_response_carries_a_correlation_id()
    {
        var client = _factory.CreateClient();

        var response = await client.GetAsync("/healthz/live");

        Assert.True(response.Headers.TryGetValues(Header, out var values));
        Assert.Matches("^[a-f0-9]{32}$", Assert.Single(values));
    }

    [Fact]
    public async Task A_correlation_id_sent_by_the_caller_is_kept()
    {
        var client = _factory.CreateClient();
        using var request = new HttpRequestMessage(HttpMethod.Get, "/healthz/live");
        request.Headers.Add(Header, "test-run-0001");

        var response = await client.SendAsync(request);

        Assert.Equal("test-run-0001", Assert.Single(response.Headers.GetValues(Header)));
    }

    [Theory]
    [InlineData("x")]                                   // too short
    [InlineData("has spaces in it")]                    // unsafe characters
    [InlineData("{\"level\":\"Fatal\"}")]               // an attempt to forge a log line
    public async Task An_unsafe_correlation_id_is_replaced(string unsafeValue)
    {
        var client = _factory.CreateClient();
        using var request = new HttpRequestMessage(HttpMethod.Get, "/healthz/live");
        request.Headers.TryAddWithoutValidation(Header, unsafeValue);

        var response = await client.SendAsync(request);

        var returned = Assert.Single(response.Headers.GetValues(Header));
        Assert.NotEqual(unsafeValue, returned);
        Assert.Matches("^[a-f0-9]{32}$", returned);
    }

    [Fact]
    public async Task Metrics_are_exposed_in_the_prometheus_format()
    {
        var client = _factory.CreateClient();
        await client.GetAsync("/healthz/live");             // at least one request to count

        var response = await client.GetAsync("/metrics");
        var body = await response.Content.ReadAsStringAsync();

        Assert.Equal(HttpStatusCode.OK, response.StatusCode);
        Assert.Contains("http_request_duration_seconds_bucket", body);
        Assert.Contains("devopslab_build_info{version=", body);
    }
}
