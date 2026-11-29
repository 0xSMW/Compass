import Foundation
import CompassCore

/// Where the cloud model is. Nothing secret lives in the repo: the endpoint comes from the build
/// (`COMPASS_CLOUD_ASSIST_ENDPOINT` build setting → Info.plist `CompassCloudAssistEndpoint`, empty by
/// default). Debug builds also read a `CompassCloudAssistEndpointOverride` user default, for development
/// only; Release builds never read it, so nothing outside the build can point transcripts at another host
/// (`scripts/check_harness_strings.sh` checks the key is absent from Release). With neither, the client
/// reports `.disabled` and the app shows plain transcripts and no step ideas (the on-device fallback).
enum CloudAssistEndpoint {
    static let infoKey = "CompassCloudAssistEndpoint"

    static var configuration: CloudAssistConfiguration {
        let built = Bundle.main.object(forInfoDictionaryKey: infoKey) as? String
        #if DEBUG
        let override = CloudAssistConfiguration(endpointString: UserDefaults.standard.string(forKey: "CompassCloudAssistEndpointOverride"))
        if override.endpoint != nil { return override }
        #endif
        return CloudAssistConfiguration(endpointString: built)
    }
}
