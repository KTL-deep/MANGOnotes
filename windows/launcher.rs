#![no_std]
#![no_main]
#![windows_subsystem = "windows"]
use core::{ffi::c_void,panic::PanicInfo,ptr};
type Handle=*mut c_void;
#[repr(C)]struct Startup{cb:u32,reserved:*mut u16,desktop:*mut u16,title:*mut u16,x:u32,y:u32,w:u32,h:u32,chars_x:u32,chars_y:u32,fill:u32,flags:u32,show:u16,reserved_count:u16,reserved_bytes:*mut u8,input:Handle,output:Handle,error:Handle}
#[repr(C)]struct Info{process:Handle,thread:Handle,pid:u32,tid:u32}
#[link(name="kernel32")]
unsafe extern "system"{
 fn GetModuleFileNameW(module:Handle,path:*mut u16,size:u32)->u32;
 fn GetCommandLineW()->*const u16;
 fn SetEnvironmentVariableW(name:*const u16,value:*const u16)->i32;
 fn CreateProcessW(app:*const u16,command:*mut u16,process_attr:Handle,thread_attr:Handle,inherit:i32,flags:u32,env:Handle,cwd:*const u16,startup:*mut Startup,info:*mut Info)->i32;
 fn WaitForSingleObject(handle:Handle,timeout:u32)->u32;
 fn GetExitCodeProcess(handle:Handle,code:*mut u32)->i32;
 fn CloseHandle(handle:Handle)->i32;
 fn ExitProcess(code:u32)->!;
}
static mut MODULE:[u16;32768]=[0;32768];
static mut RUNTIME:[u16;32768]=[0;32768];
static mut COMMAND:[u16;32768]=[0;32768];
static mut APP:[u16;32768]=[0;32768];
unsafe fn ascii(out:*mut u16,at:&mut usize,s:&[u8]){for c in s{if *at>=32760{ExitProcess(2)}out.add(*at).write(*c as u16);*at+=1;}out.add(*at).write(0);}
unsafe fn copy(out:*mut u16,at:&mut usize,src:*const u16,count:usize){let mut i=0;while i<count{if *at>=32760{ExitProcess(2)}out.add(*at).write(src.add(i).read());*at+=1;i+=1;}out.add(*at).write(0);}
unsafe fn env(name:&[u16],value:*const u16){SetEnvironmentVariableW(name.as_ptr(),value);}
#[unsafe(no_mangle)]pub unsafe extern "system" fn mainCRTStartup()->!{
 let module=ptr::addr_of_mut!(MODULE).cast::<u16>();let runtime=ptr::addr_of_mut!(RUNTIME).cast::<u16>();let command=ptr::addr_of_mut!(COMMAND).cast::<u16>();let app=ptr::addr_of_mut!(APP).cast::<u16>();
 let len=GetModuleFileNameW(ptr::null_mut(),module,32768) as usize;if len==0||len>=32768{ExitProcess(2)}
 let mut root=len;while root>0&&module.add(root-1).read()!=92{root-=1;}if root==0{ExitProcess(2)}root-=1;
 let mut n=0;copy(runtime,&mut n,module,root);ascii(runtime,&mut n,b"\\runtime");
 env(&[68,79,84,78,69,84,95,82,79,79,84,0],runtime);
 env(&[68,79,84,78,69,84,95,82,79,79,84,95,88,54,52,0],runtime);
 env(&[68,79,84,78,69,84,95,77,85,76,84,73,76,69,86,69,76,95,76,79,79,75,85,80,0],[48u16,0].as_ptr());
 let mut a=0;copy(app,&mut a,runtime,n);ascii(app,&mut a,b"\\dotnet.exe");
 let mut c=0;ascii(command,&mut c,b"\"");copy(command,&mut c,app,a);ascii(command,&mut c,b"\" \"");copy(command,&mut c,module,root);ascii(command,&mut c,b"\\MANGOnotes.dll\"");
 let original=GetCommandLineW();let mut offset=0;
 if original.read()==34{offset=1;while original.add(offset).read()!=0&&original.add(offset).read()!=34{offset+=1;}if original.add(offset).read()==34{offset+=1;}}
 else{while original.add(offset).read()!=0&&original.add(offset).read()!=32{offset+=1;}}
 let mut tail=0;while original.add(offset+tail).read()!=0{tail+=1;}copy(command,&mut c,original.add(offset),tail);
 let mut startup:Startup=core::mem::zeroed();startup.cb=core::mem::size_of::<Startup>() as u32;
 let mut info:Info=core::mem::zeroed();
 if CreateProcessW(app,command,ptr::null_mut(),ptr::null_mut(),0,0x08000000,ptr::null_mut(),ptr::null(),&mut startup,&mut info)==0{ExitProcess(3)}
 WaitForSingleObject(info.process,0xffffffff);let mut code=0;GetExitCodeProcess(info.process,&mut code);CloseHandle(info.thread);CloseHandle(info.process);ExitProcess(code)
}
#[panic_handler]fn panic(_: &PanicInfo)->!{unsafe{ExitProcess(1)}}
