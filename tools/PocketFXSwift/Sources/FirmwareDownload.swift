// SPDX-License-Identifier: GPL-3.0-only
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct GitHubFirmwareSource: Equatable {
    let owner:String, repository:String, tag:String?, assetName:String?
    static func parse(_ text:String) throws -> GitHubFirmwareSource {
        guard let c=URLComponents(string:text.trimmingCharacters(in:.whitespacesAndNewlines)),
              c.scheme?.lowercased()=="https",c.host?.lowercased()=="github.com",
              c.user==nil,c.password==nil,c.port==nil else {throw FXError("Paste an https://github.com release or .fwsc asset link.")}
        let encoded=c.percentEncodedPath.split(separator:"/",omittingEmptySubsequences:true)
        let p=try encoded.map { item -> String in
            guard let s=String(item).removingPercentEncoding,!s.contains("\0") else {throw FXError("Invalid GitHub link.")};return s
        }
        guard p.count>=4,p[2]=="releases",
              [p[0],p[1]].allSatisfy({$0.range(of:"^[A-Za-z0-9][A-Za-z0-9._-]{0,99}$",options:.regularExpression) != nil}) else {
            throw FXError("Use a GitHub release page or its .fwsc download link.")
        }
        if p[3]=="latest" {
            if p.count==4 {return GitHubFirmwareSource(owner:p[0],repository:p[1],tag:nil,assetName:nil)}
            if p.count==6,p[4]=="download" {return GitHubFirmwareSource(owner:p[0],repository:p[1],tag:nil,assetName:p[5])}
        }
        if p[3]=="tag",p.count>=5 {return GitHubFirmwareSource(owner:p[0],repository:p[1],tag:p[4...].joined(separator:"/"),assetName:nil)}
        if p[3]=="download",p.count>=6 {return GitHubFirmwareSource(owner:p[0],repository:p[1],tag:p[4..<(p.count-1)].joined(separator:"/"),assetName:p.last)}
        throw FXError("Use a GitHub release page or its .fwsc download link.")
    }
    var apiURL:URL {
        let allowed=CharacterSet.alphanumerics.union(CharacterSet(charactersIn:"-._~"))
        let parts=["repos",owner,repository,"releases"]+(tag.map{["tags",$0]} ?? ["latest"])
        return URL(string:"https://api.github.com/"+parts.map{$0.addingPercentEncoding(withAllowedCharacters:allowed)!}.joined(separator:"/"))!
    }
}

struct GitHubFirmwareAsset: Decodable,Identifiable,Equatable {
    let id:Int, name:String, size:Int, browser_download_url:String
    let digest:String?
    let state:String?
    var expectedSHA:String? { get throws {try digest.map {try FirmwareInput.pastedDigest($0)}} }
    var url:URL {URL(string:browser_download_url)!} // validated by the catalog before use
}
struct GitHubFirmwareCatalog {
    let source:GitHubFirmwareSource, tag:String, assets:[GitHubFirmwareAsset]
    private struct Release:Decodable {let tag_name:String, assets:[GitHubFirmwareAsset];let draft:Bool?}
    static func parse(_ data:Data,source:GitHubFirmwareSource) throws -> GitHubFirmwareCatalog {
        guard data.count<=1024*1024 else {throw FXError("GitHub release metadata is too large.")}
        let release:Release
        do {release=try JSONDecoder().decode(Release.self,from:data)}
        catch {throw FXError("GitHub did not return valid release metadata.")}
        guard release.draft != true,!release.tag_name.isEmpty,source.tag==nil || source.tag==release.tag_name else {
            throw FXError("GitHub release does not match the requested tag.")
        }
        let candidates=release.assets.filter {$0.name.lowercased().hasSuffix(".fwsc")}
        guard !candidates.isEmpty else {throw FXError("This release has no .fwsc firmware assets. Choose a firmware release, or open a local FWSC/ZIP.")}
        guard Set(candidates.map{$0.id}).count==candidates.count,Set(candidates.map{$0.name}).count==candidates.count else {
            throw FXError("GitHub release has ambiguous firmware assets.")
        }
        for asset in candidates {
            guard asset.id>0,asset.state==nil || asset.state=="uploaded",asset.name.utf8.count<=255,
                  !asset.name.contains(where:{"/\\\r\n\0".contains($0)}),
                  let target=try? GitHubFirmwareSource.parse(asset.browser_download_url),
                  target.owner.lowercased()==source.owner.lowercased(),target.repository.lowercased()==source.repository.lowercased(),
                  target.tag==release.tag_name,target.assetName==asset.name else {throw FXError("GitHub asset does not belong to this release.")}
            _=try asset.expectedSHA
        }
        if let name=source.assetName {
            guard candidates.contains(where:{$0.name==name}) else {throw FXError("The linked firmware asset is not in this GitHub release.")}
        }
        return GitHubFirmwareCatalog(source:source,tag:release.tag_name,assets:candidates)
    }
    func download(_ asset:GitHubFirmwareAsset,fetch:(URL,Int)throws->Data = GitHubFirmwareHTTP.fetch) throws -> FirmwareInput {
        guard assets.contains(asset),(1024...2097152).contains(asset.size) else {throw FXError("Choose a firmware asset between 1 KiB and 2 MiB.")}
        let bytes=try fetch(asset.url,asset.size)
        guard bytes.count==asset.size else {throw FXError("GitHub download size does not match the release asset.")}
        return FirmwareInput(name:asset.name,bytes:bytes,checksums:try asset.expectedSHA.map{[$0]} ?? [])
    }
    static func load(_ source:GitHubFirmwareSource,fetch:(URL,Int)throws->Data = GitHubFirmwareHTTP.fetch) throws -> GitHubFirmwareCatalog {
        try parse(fetch(source.apiURL,1024*1024),source:source)
    }
}

// Fetch bounded bytes on the model's worker queue; no MIDI/device operations.
// Only GitHub HTTPS/CDN redirects are accepted, with an explicit size ceiling.
enum GitHubFirmwareHTTP {
    static func permitted(_ url:URL) -> Bool {
        guard let c=URLComponents(url:url,resolvingAgainstBaseURL:false),c.scheme?.lowercased()=="https",
              c.user==nil,c.password==nil,c.port==nil,let host=c.host?.lowercased() else {return false}
        return ["api.github.com","github.com","release-assets.githubusercontent.com","objects.githubusercontent.com","github-releases.githubusercontent.com"].contains(host)
    }
    static func fetch(_ url:URL,_ maximum:Int) throws -> Data {
        try fetch(url,maximum,configuration:URLSessionConfiguration.ephemeral)
    }
    static func fetch(_ url:URL,_ maximum:Int,configuration:URLSessionConfiguration) throws -> Data {
        guard permitted(url),(1...2097152).contains(maximum) else {throw FXError("Unsupported firmware download URL or size.")}
        let transfer=Transfer(maximum:maximum)
        configuration.timeoutIntervalForRequest=30;configuration.timeoutIntervalForResource=90
        configuration.httpCookieStorage=nil;configuration.urlCredentialStorage=nil;configuration.urlCache=nil
        let queue=OperationQueue();queue.maxConcurrentOperationCount=1
        let session=URLSession(configuration:configuration,delegate:transfer,delegateQueue:queue)
        defer {session.invalidateAndCancel()}
        var request=URLRequest(url:url);request.setValue("Pocket-Updater/0.3.11",forHTTPHeaderField:"User-Agent")
        if url.host=="api.github.com" {request.setValue("application/vnd.github+json",forHTTPHeaderField:"Accept");request.setValue("2022-11-28",forHTTPHeaderField:"X-GitHub-Api-Version")}
        let task=session.dataTask(with:request);task.resume()
        guard transfer.done.wait(timeout:.now()+95) == .success else {task.cancel();throw FXError("GitHub download timed out. Try again or choose the downloaded file.")}
        return try transfer.result!.get()
    }
    private final class Transfer:NSObject,URLSessionDataDelegate {
        let maximum:Int,done=DispatchSemaphore(value:0)
        var bytes=Data(),failure:Error?,result:Result<Data,Error>?,redirects=0
        init(maximum:Int) {self.maximum=maximum}
        func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest,completionHandler:@escaping(URLRequest?)->Void) {
            redirects+=1
            guard redirects<=5,let url=request.url,GitHubFirmwareHTTP.permitted(url) else {
                failure=FXError("GitHub redirected the download to an unsupported destination.");completionHandler(nil);return
            }
            completionHandler(request)
        }
        func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive response:URLResponse,completionHandler:@escaping(URLSession.ResponseDisposition)->Void) {
            guard let response=response as? HTTPURLResponse,(200...299).contains(response.statusCode) else {
                let status=(response as? HTTPURLResponse)?.statusCode ?? 0
                if failure==nil {failure=FXError(status==403 || status==429 ? "GitHub temporarily limited the request. Try later, or open the downloaded FWSC and paste its SHA-256." : "GitHub request failed (HTTP \(status)). Check the public release link.")}
                completionHandler(.cancel);return
            }
            guard response.expectedContentLength<=Int64(maximum) else {failure=FXError("GitHub download exceeds the allowed size.");completionHandler(.cancel);return}
            completionHandler(.allow)
        }
        func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive data:Data) {
            guard data.count<=maximum-bytes.count else {failure=FXError("GitHub download exceeds the allowed size.");dataTask.cancel();return}
            bytes.append(data)
        }
        func urlSession(_ session:URLSession,task:URLSessionTask,didCompleteWithError error:Error?) {
            if let error=failure ?? error {result = .failure(error)} else {result = .success(bytes)}
            done.signal()
        }
    }
}
