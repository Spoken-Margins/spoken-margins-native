package relay

// Waiting reports how many callers wait on another's upstream fetch. Tests
// use it to wait on state instead of the clock.
func (c *Cache) Waiting() int { return c.waiting() }
