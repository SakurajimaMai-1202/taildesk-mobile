package com.taildesk.mobile

import com.taildesk.mobile.HostEndpoint.Parsed
import com.taildesk.mobile.HostEndpoint.Problem
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/**
 * [HostEndpoint] 的 JVM 單元測試。這裡的位址都是私有網段、Tailscale 網段或文件專用網段
 * （203.0.113.0/24）的例子，不是任何真實機器的位址。
 */
class HostEndpointTest {
    private fun ok(input: String): HostEndpoint = when (val parsed = HostEndpoint.parse(input)) {
        is Parsed.Ok -> parsed.endpoint
        is Parsed.Rejected -> {
            fail("$input 應該被接受，卻是 ${parsed.problem}")
            throw AssertionError()
        }
    }

    private fun rejected(input: String): Problem = when (val parsed = HostEndpoint.parse(input)) {
        is Parsed.Ok -> {
            fail("$input 應該被拒絕")
            throw AssertionError()
        }
        is Parsed.Rejected -> parsed.problem
    }

    @Test
    fun emptyInputIsRejected() {
        assertEquals(Problem.EMPTY, rejected(""))
        assertEquals(Problem.EMPTY, rejected("   "))
    }

    @Test
    fun httpsIsServeMode() {
        val endpoint = ok("https://host.example.ts.net")
        assertFalse(endpoint.isDirectMode)
        assertEquals("host.example.ts.net", endpoint.host)
        assertEquals("https://host.example.ts.net", endpoint.url)
    }

    @Test
    fun hostNameWithoutSchemeGetsHttps() {
        val endpoint = ok("  host.example.ts.net:7443 ")
        assertFalse(endpoint.isDirectMode)
        assertEquals("https://host.example.ts.net:7443", endpoint.url)
    }

    @Test
    fun schemeAndHostAreComparedWithoutCase() {
        val endpoint = ok("HTTPS://Host.Example.TS.NET")
        assertFalse(endpoint.isDirectMode)
        assertEquals("host.example.ts.net", endpoint.host)
    }

    @Test
    fun privateIpv4WithoutSchemeGetsHttpAndDirectMode() {
        val endpoint = ok("10.0.0.5:7444")
        assertTrue(endpoint.isDirectMode)
        assertEquals("10.0.0.5", endpoint.host)
        assertEquals("http://10.0.0.5:7444", endpoint.url)
    }

    @Test
    fun tokenInTheUrlKeepsItsCase() {
        val endpoint = ok("http://192.168.0.10:7444/?token=AbC123")
        assertTrue(endpoint.isDirectMode)
        assertEquals("http://192.168.0.10:7444/?token=AbC123", endpoint.url)

        val bare = ok("192.168.0.10:7444/?token=AbC123")
        assertEquals("http://192.168.0.10:7444/?token=AbC123", bare.url)
    }

    @Test
    fun httpIsAllowedOnlyForPrivateAndTailscaleIpv4() {
        for (host in listOf("10.0.0.5", "172.16.0.1", "172.31.255.255", "192.168.0.10", "100.64.0.1", "100.127.255.254")) {
            assertTrue("$host 應該可以用 http", ok("http://$host:7444").isDirectMode)
        }
        for (host in listOf("203.0.113.5", "172.15.0.1", "172.32.0.1", "192.169.0.1", "100.63.255.255", "100.128.0.1", "11.0.0.1")) {
            assertEquals("$host 不該可以用 http", Problem.CLEARTEXT_NOT_PRIVATE_IPV4, rejected("http://$host:7444"))
        }
    }

    @Test
    fun httpToAHostNameIsRejected() {
        assertEquals(Problem.CLEARTEXT_NOT_PRIVATE_IPV4, rejected("http://host.example.ts.net"))
        assertEquals(Problem.CLEARTEXT_NOT_PRIVATE_IPV4, rejected("http://localhost:7444"))
    }

    @Test
    fun httpsToAnyHostIsAccepted() {
        assertFalse(ok("https://203.0.113.5").isDirectMode)
        assertFalse(ok("https://10.0.0.5:7443").isDirectMode)
    }

    @Test
    fun otherSchemesAreRejected() {
        assertEquals(Problem.UNSUPPORTED_SCHEME, rejected("ftp://10.0.0.5"))
        assertEquals(Problem.UNSUPPORTED_SCHEME, rejected("ws://host.example.ts.net"))
    }

    @Test
    fun userInfoIsRejected() {
        assertEquals(Problem.MALFORMED, rejected("http://user:secret@10.0.0.5:7444"))
        assertEquals(Problem.MALFORMED, rejected("https://user@host.example.ts.net"))
    }

    @Test
    fun badPortsAndBrokenUrlsAreRejected() {
        assertEquals(Problem.MALFORMED, rejected("http://10.0.0.5:0"))
        assertEquals(Problem.MALFORMED, rejected("http://10.0.0.5:70000"))
        assertEquals(Problem.MALFORMED, rejected("https://not a url"))
        assertEquals(Problem.MALFORMED, rejected("not a url"))
        assertEquals(Problem.MALFORMED, rejected("https://"))
    }

    @Test
    fun privateRangeChecks() {
        assertTrue(HostEndpoint.isPrivateIpv4("10.255.255.255"))
        assertTrue(HostEndpoint.isPrivateIpv4("100.64.0.0"))
        assertFalse(HostEndpoint.isPrivateIpv4("010.0.0.5"))
        assertFalse(HostEndpoint.isPrivateIpv4("10.0.0"))
        assertFalse(HostEndpoint.isPrivateIpv4("10.0.0.256"))
        assertFalse(HostEndpoint.isPrivateIpv4("10.0.0.5.1"))
        assertFalse(HostEndpoint.isPrivateIpv4("host.example.ts.net"))
        assertFalse(HostEndpoint.isPrivateIpv4(""))
    }

    @Test
    fun tailscaleRangeChecks() {
        assertTrue(HostEndpoint.isTailscaleIpv4("100.64.0.1"))
        assertTrue(HostEndpoint.isTailscaleIpv4("100.127.255.255"))
        assertFalse(HostEndpoint.isTailscaleIpv4("100.63.0.1"))
        assertFalse(HostEndpoint.isTailscaleIpv4("100.128.0.1"))
        assertFalse(HostEndpoint.isTailscaleIpv4("10.0.0.5"))
        assertFalse(HostEndpoint.isTailscaleIpv4("192.168.0.10"))
    }
}
