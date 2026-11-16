package com.omer.sheket

import java.time.Instant
import java.time.ZoneId
import java.time.ZoneOffset

/** Resolves the system zone's UTC offset for [instant], so Health Connect
 * records carry the device's real offset instead of being written as UTC. */
fun zoneOffsetFor(instant: Instant): ZoneOffset = ZoneId.systemDefault().rules.getOffset(instant)
