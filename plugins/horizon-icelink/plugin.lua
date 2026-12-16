register {
  name = "Horizon iCE LiNK",
  namespace = "horizon-icelink",
  capabilities = { "graphql" },
}

-- Every command takes an optional integration instance ID (igi_...) first;
-- without one, the single Horizon iCE LiNK instance in the selected environment
-- is used.
--
--   cococo horizon-icelink instances
--   cococo horizon-icelink status
--   cococo horizon-icelink devices
--   cococo horizon-icelink live [DEVICE_ID ...]
--   cococo horizon-icelink sync
--   cococo horizon-icelink control
--   cococo horizon-icelink run ACTION [JSON]
local commands = require("lib.commands")(graphql, print)
exports.instances = commands.instances
exports.status = commands.status
exports.devices = commands.devices
exports.live = commands.live
exports.sync = commands.sync
exports.control = commands.control
exports.run = commands.run
