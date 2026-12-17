package com.taildesk.mobile

import org.junit.Assert.assertEquals
import org.junit.Test

class TrackpadMappingTest {
    @Test fun mapsVisiblePictureInsteadOfWholeTablet() {
        assertEquals(0.5f, pointerFraction(500f, 100, 800), 0.00001f)
        assertEquals(0.25f, pointerFraction(300f, 100, 800), 0.00001f)
    }

    @Test fun clampsDragBeyondPictureEdges() {
        assertEquals(0f, pointerFraction(0f, 100, 800), 0f)
        assertEquals(1f, pointerFraction(901f, 100, 800), 0f)
    }

    @Test fun accountsForZoomedPictureOutsideView() {
        assertEquals(0.25f, pointerFraction(0f, -300, 1200), 0.00001f)
    }
}
