using System;
using System.IO;
using System.Text;
using System.Security.Cryptography;
using System.Collections.Generic;
using System.Diagnostics;
using System.Text.RegularExpressions;

public sealed class InstallOutcome {
 public bool Success, Reboot;
 public string Error, Warning;
}
public static class InstallerEngine {
 public const string Magic="HWPCPACKAGE00002";
 static bool ValidRun(string run){return run!=null && Regex.IsMatch(run,@"\A[a-f0-9]{32}\z",RegexOptions.CultureInvariant);}
 internal static FileStream HoldCore(string path){
  var core=new FileStream(path,FileMode.Open,FileAccess.Read,FileShare.Read,1048576,FileOptions.SequentialScan);
  try {
   if(core.Length<=0 || core.Length!=BuildInfo.PayloadLength)
    throw new InvalidDataException("安装文件长度校验失败，请重新获取安装包。");
   using(var sha=SHA256.Create()){
    string actual=BitConverter.ToString(sha.ComputeHash(core)).Replace("-","");
    if(!String.Equals(actual,BuildInfo.PayloadHash,StringComparison.Ordinal))
     throw new InvalidDataException("安装文件校验失败，请重新获取安装包。");
   }
   return core;
  }catch{core.Dispose();throw;}
 }
 public static Process StartCore(string file,string log,string workingDirectory,string run=null){
  if(run!=null && !ValidRun(run))throw new ArgumentException("无效的安装运行标识。","run");
  string tag=run==null?"":" /V1RUN="+run;
  return Process.Start(new ProcessStartInfo(file,"/SP- /VERYSILENT /SUPPRESSMSGBOXES /NORESTART"+tag+" /LOG=\""+log+"\""){UseShellExecute=false,CreateNoWindow=true,WorkingDirectory=workingDirectory});
 }
 public static Dictionary<string,string> ReadValues(string path) {
  var values=new Dictionary<string,string>(StringComparer.OrdinalIgnoreCase);
  foreach(var line in File.ReadAllLines(path,Encoding.UTF8)){int i=line.IndexOf('=');if(i>0)values[line.Substring(0,i).Trim()]=line.Substring(i+1).Trim();}
  return values;
 }
 public static string Value(Dictionary<string,string> values,string key){string v;return values.TryGetValue(key,out v)?v:"";}
 static readonly Regex ReceiptLine=new Regex(
  @"^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\.\d{3}   HWPCMOD-V1\|(?<run>[a-f0-9]{32})\|(?<data>.*)\z",RegexOptions.CultureInvariant);
 static readonly Regex RunReceipt=new Regex(
  @"\A(?:OK\|0\|(?<reboot>[01])|FAIL\|(?<phase>wrapper|main|recorder|receipt)\|(?<code>-?\d{1,10})\|(?<reason>[^\p{Cc}\p{Cf}\u2028\u2029]{1,1024}))\z",
  RegexOptions.CultureInvariant);
 sealed class ComponentReceipt {
     readonly bool tablet;
     int count;
     bool valid;
     string detail;
     static readonly Regex Body=new Regex(@"\A\|([A-Za-z]{1,30})\|([^|\p{C}\p{Zl}\p{Zp}]{0,160})\z",RegexOptions.CultureInvariant);
     public ComponentReceipt(bool tablet){this.tablet=tablet;}
     public void Observe(string body) {
         if(count<2)count++;
         var m=Body.Match(body);
         if(!m.Success)return;
         string state=m.Groups[1].Value, note=m.Groups[2].Value.Trim();
         if(tablet && (state=="AlreadyPublished" || state=="Staged" || state=="StagedFromBundle")) {
             if(m.Groups[2].Length==0) {
                 valid=true;
                 if(detail==null)detail="平板显示驱动已入库，虚拟总线和显示设备的状态待确认。";
             }
             return;
         }
         bool healthy=tablet ? state=="DriverBound"
                             : state=="Healthy" || state=="Restored";
         if(healthy){valid=valid || m.Groups[2].Length==0;return;}
         bool known=state=="CheckFailed" || state=="ElevationDeclined" ||
             (tablet ? state=="SourceAbsent" || state=="RestartRequired" || state=="DriverSetupFailed" ||
                       state=="UnsupportedSource" || state=="Unconfirmed" || state=="AwaitingBus" || state=="AwaitingDisplay" ||
                       state=="BusPackageMissing" || state=="BusNeedsAttention" || state=="BusUnconfirmed" ||
                       state=="DeviceNeedsAttention"
                     : state=="UnknownBase" || state=="NeedsAdministrator" || state=="UnsafePath" ||
                       state=="OtherVersionPreserved");
         if(known && note.Length>0){valid=true;if(detail==null)detail=note;}
     }
     public string Warning() {
         if(count==1 && valid)return detail;
         string pending=tablet?"平板显示驱动的安装结果待确认。":"镜像与设备页面组件的安装结果待确认。";
         return detail==null?pending:pending+" "+detail;
     }
 }
 public static InstallOutcome ReadRunOutcome(int exitCode,string log,string run) {
  if(!ValidRun(run))return new InstallOutcome{Error="安装运行标识无效。"};
  try {
   using(var file=new FileStream(log,FileMode.Open,FileAccess.Read,FileShare.ReadWrite|FileShare.Delete)){
    using(var reader=new StreamReader(file,Encoding.UTF8,true)){
     Match receipt=null;
     var tablet=new ComponentReceipt(true);
     var devices=new ComponentReceipt(false);
     string downloadState=null,hmsState=null;
     var componentLine=new Regex(@"^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\.\d{3}   HWPCMOD-(TABLET|DEVICERESOURCES|DOWNLOADDEFAULTS|HMSCORE)\|"+Regex.Escape(run)+@"(?=\||\z)(.*)\z",RegexOptions.CultureInvariant);
     for(string line;(line=reader.ReadLine())!=null;){
      var component=componentLine.Match(line);
      if(component.Success){
       if(component.Groups[1].Value=="HMSCORE"){
        hmsState=hmsState==null?component.Groups[2].Value:"duplicate";
        continue;
       }
       if(component.Groups[1].Value=="DOWNLOADDEFAULTS"){
        downloadState=downloadState==null?component.Groups[2].Value:"duplicate";
        continue;
       }
       (component.Groups[1].Value=="TABLET"?tablet:devices).Observe(component.Groups[2].Value);
       continue;
      }
      var header=ReceiptLine.Match(line);
      if(!header.Success || header.Groups["run"].Value!=run)continue;
      if(receipt!=null)return new InstallOutcome{Error="本次日志出现重复的安装结果。请保留这份日志。"};
      receipt=RunReceipt.Match(header.Groups["data"].Value);
      if(!receipt.Success)return new InstallOutcome{Error="本次安装回执格式不完整。请保留这份日志。"};
     }
     if(receipt!=null){
      if(receipt.Groups["phase"].Success){
       if(exitCode!=4)return new InstallOutcome{Error="安装进程退出码 "+exitCode+" 与本次失败回执不一致。请保留这份日志。"};
       string phase=receipt.Groups["phase"].Value;
       string title=phase=="main"?"主安装流程":phase=="recorder"?"录制引擎":phase=="receipt"?"安装结果校验":"安装启动程序";
       return new InstallOutcome{Error=title+"失败（"+receipt.Groups["code"].Value+"）："+receipt.Groups["reason"].Value};
      }
      if(exitCode==0){
       var notes=new List<string>();
       if(hmsState==null)
        notes.Add("本次安装缺少 HMS Core 的检查结果，账号登录功能待确认。");
       else if(hmsState!="|Ready" && hmsState!="|Registered" && hmsState!="|Installed")
        notes.Add(hmsState=="|RestartRequired"?"HMS Core 需要重启后复核。":
            hmsState=="|WucsChanged"?"HMS Core 安装后未能确认原有 WUCS 组件完整，多屏协同可能无法使用。":"HMS Core 待确认，账号登录可能受影响。请查看安装日志中的 HMSCORE 记录。");
       foreach(string note in new[]{tablet.Warning(),devices.Warning(),DownloadPreferenceWarning(downloadState)})
        if(note!=null)notes.Add(note);
       return new InstallOutcome{Success=true,Reboot=receipt.Groups["reboot"].Value=="1",Warning=notes.Count==0?null:String.Join(" ",notes)};
      }
     }
    }
   }
  }catch(IOException){return new InstallOutcome{Error="无法读取本次安装日志。安装进程退出码 "+exitCode+"。"};}
   catch(UnauthorizedAccessException){return new InstallOutcome{Error="当前账号无法读取本次安装日志。"};}
  return new InstallOutcome{Error="安装进程退出码 "+exitCode+"，缺少与此次运行一致的完成确认。请保留本次日志。"};
 }
 static string DownloadPreferenceWarning(string state){
  if(state=="|Ready")return null;
  if(state=="|NeedsAdministrator")return "管家和驱动的默认下载偏好需要管理员权限才能保存。";
  if(state=="|FirstRunOnObserved")return "安装结束时，管家或驱动的自动更新至少有一项开启。可在设置中心的“系统和更新”中查看。";
  if(state=="|Unrecognized")return "已保留当前版本的下载偏好，请在设置中心确认管家和驱动的开关。";
  return "管家和驱动的默认下载偏好待确认。";
 }
 public static InstallOutcome ReadOutcome(int code,string path,DateTime since) {
  var r=new InstallOutcome();
  if(code!=0){r.Error="安装未完成（退出码 "+code+"）。请查看日志了解原因。";}
  try {
   if(!File.Exists(path)||File.GetLastWriteTimeUtc(path)<since){if(r.Error==null)r.Error="未收到本次安装的完成确认。请查看安装日志。";return r;}
   var v=ReadValues(path);
   if(code==0&&Value(v,"ExitCode")=="0"&&Value(v,"Success")=="1"){r.Success=true;r.Reboot=Value(v,"RebootRequired")=="1";return r;}
   var message=Value(v,"Failure");if(message.Length>0)r.Error=message;
   if(r.Error==null)r.Error="安装流程未确认成功。请查看安装日志。";
  } catch(Exception e){r.Error="无法读取安装结果："+e.Message;}
  return r;
 }
 public static void ExtractBundle(string source,string destination,Action<double> report) {
  bool success=false,createdFile=false;
  try {
   using(var input=new FileStream(source,FileMode.Open,FileAccess.Read,FileShare.Read,1048576,FileOptions.SequentialScan)){
    if(input.Length<56)throw new InvalidDataException("安装包不完整，请重新获取安装包。");
    input.Position=input.Length-56;var footer=new byte[56];ReadExactly(input,footer,56);
    long length=BitConverter.ToInt64(footer,32);
    if(Encoding.ASCII.GetString(footer,40,16)!=Magic||length!=BuildInfo.PayloadLength||length>input.Length-56||length<=0)throw new InvalidDataException("安装包结构校验失败。");
    string headerHash=BitConverter.ToString(footer,0,32).Replace("-","");
    if(headerHash!=BuildInfo.PayloadHash)throw new InvalidDataException("安装包校验值不正确。");
    input.Position=input.Length-56-length;
    using(var output=new FileStream(destination,FileMode.CreateNew,FileAccess.Write,FileShare.None,1048576,FileOptions.SequentialScan))
    using(var sha=SHA256.Create()) {
     createdFile=true;
     byte[] buffer=new byte[1048576];long copied=0;DateTime last=DateTime.MinValue;
     while(copied<length){int n=input.Read(buffer,0,(int)Math.Min(buffer.Length,length-copied));if(n==0)throw new EndOfStreamException("安装包内容不完整。");output.Write(buffer,0,n);sha.TransformBlock(buffer,0,n,buffer,0);copied+=n;if((DateTime.UtcNow-last).TotalMilliseconds>100){report((double)copied/length);last=DateTime.UtcNow;}}
     sha.TransformFinalBlock(new byte[0],0,0);
     if(BitConverter.ToString(sha.Hash).Replace("-","")!=BuildInfo.PayloadHash)throw new InvalidDataException("安装文件校验失败，请重新获取安装包。");
     output.Flush(true);
    }
   }
   success=true;report(1);
  } finally {if(createdFile&&!success&&File.Exists(destination))try{File.Delete(destination);}catch{}}
 }
 static void ReadExactly(Stream s,byte[] b,int count){int p=0;while(p<count){int n=s.Read(b,p,count-p);if(n==0)throw new EndOfStreamException();p+=n;}}
}
